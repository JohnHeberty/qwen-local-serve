"""Expose the two Qwen4 backends under one OpenAI-compatible endpoint."""

from contextlib import asynccontextmanager

import httpx
from fastapi import FastAPI, Request
from fastapi.responses import JSONResponse, StreamingResponse

TEXT_BACKEND = "http://127.0.0.1:18020"
VISION_BACKEND = "http://127.0.0.1:18021"
IMAGE_TYPES = ("image_url", "input_image", "image", "image_embeds")


@asynccontextmanager
async def lifespan(app: FastAPI):
    timeout = httpx.Timeout(300.0, connect=3.0)
    async with httpx.AsyncClient(timeout=timeout, trust_env=False) as client:
        app.state.client = client
        yield


app = FastAPI(lifespan=lifespan, docs_url=None, redoc_url=None, openapi_url=None)


def contains_image(messages: list) -> bool:
    for message in messages:
        if not isinstance(message, dict):
            continue
        content = message.get("content")
        if isinstance(content, list) and any(
            isinstance(part, dict) and part.get("type") in IMAGE_TYPES
            for part in content
        ):
            return True
    return False


def api_error(message: str, status: int):
    error_type = "invalid_request_error" if status == 400 else "server_error"
    return JSONResponse(
        {"error": {"message": message, "type": error_type}},
        status_code=status,
    )


async def forward(request: Request, backend: str, body: bytes = b""):
    headers = {"accept-encoding": "identity"}
    for name in ("authorization", "content-type", "accept", "x-request-id"):
        if name in request.headers:
            headers[name] = request.headers[name]

    client = request.app.state.client
    upstream = client.build_request(
        request.method,
        backend + request.url.path,
        params=request.query_params.multi_items(),
        headers=headers,
        content=body,
    )
    try:
        response = await client.send(upstream, stream=True)
    except httpx.TimeoutException:
        return api_error("O backend do Qwen4 excedeu o tempo de espera.", 504)
    except httpx.RequestError:
        return api_error("O backend do Qwen4 está indisponível.", 502)

    async def stream():
        try:
            async for chunk in response.aiter_raw():
                yield chunk
        finally:
            await response.aclose()

    response_headers = {
        name: response.headers[name]
        for name in ("content-type", "content-encoding", "cache-control", "x-request-id")
        if name in response.headers
    }
    response_headers["X-Qwen-Backend"] = "vision" if backend == VISION_BACKEND else "text"
    return StreamingResponse(stream(), status_code=response.status_code, headers=response_headers)


@app.get("/health")
@app.get("/v1/models")
async def text_backend(request: Request):
    return await forward(request, TEXT_BACKEND)


@app.post("/v1/chat/completions")
async def chat(request: Request):
    body = await request.body()
    try:
        payload = await request.json()
    except ValueError:
        return api_error("Corpo JSON inválido.", 400)
    if not isinstance(payload, dict) or not isinstance(payload.get("messages"), list):
        return api_error("Envie um objeto JSON com uma lista de mensagens.", 400)

    # Reprocess historical images so follow-ups can still refer to them.
    backend = VISION_BACKEND if contains_image(payload["messages"]) else TEXT_BACKEND
    return await forward(request, backend, body)
