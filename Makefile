##############################################################################
# Qwen4-35B-A3B — stack vLLM (servidor systemd + playground + LiteLLM)
# Uso: make help
#
# Stack:
#   - servidor: vLLM 0.35 + MTP, TP=2 em 2x RTX 3090, via systemd (qwen4-35b, porta 18020)
#   - playground: container docker vllm-playground (UI em :7860, network host)
#   - LiteLLM: proxy OpenAI em :4000 (docker compose em infra/litellm)
##############################################################################

PROJECT_ROOT := $(shell pwd)
# sudo só quando não-root (em container root, fica vazio)
SUDO         := $(shell [ "$$(id -u)" = "0" ] && echo "" || echo sudo)

# ── Servidor systemd ─────────────────────────────────────────────────────────
SERVICE_NAME ?= qwen4-35b
SERVICE_UNIT ?= $(PROJECT_ROOT)/infra/qwen4-35b.service
SERVICE_DEST ?= /etc/systemd/system/$(SERVICE_NAME).service
LOG          ?= $(PROJECT_ROOT)/data/logs/qwen4-35b.log
PORT         ?= 18020

# ── Docker compose ───────────────────────────────────────────────────────────
COMPOSE_PLAYGROUND ?= $(PROJECT_ROOT)/docker-compose.yml
COMPOSE_LITELLM    ?= $(PROJECT_ROOT)/infra/litellm/docker-compose.yml
LITELLM_ENV        ?= $(PROJECT_ROOT)/infra/litellm/.env

# ── Rotação de logs ───────────────────────────────────────────────────────────
LOGROTATE_DEST     ?= /etc/logrotate.d/qwen-logs

# ── Engine / pesos (fora do git, em /root/qwen-assets) ───────────────────────
ENGINE ?= /root/qwen-assets/engines/qwen38-27b-rtx3090
VENV   ?= /root/qwen-assets/engines/venv-qwen4
MODEL  ?= /root/qwen-assets/models/Qwen4-35B-A3B-HyperQwen

.DEFAULT_GOAL := help

.PHONY: help setup setup-env setup-venv setup-model \
        start stop restart status logs \
        install-service uninstall-service \
        install-logrotate uninstall-logrotate \
        doctor \
        playground-up playground-down playground-logs playground-build \
        litellm-start litellm-stop \
        test

##############################################################################
# SERVIDOR (systemd qwen4-35b)
##############################################################################
start:
	$(SUDO) systemctl start $(SERVICE_NAME)
	@echo "✓ Serviço iniciado. Estado: make status"

stop:
	$(SUDO) systemctl stop $(SERVICE_NAME)
	@echo "✓ Serviço parado."

restart:
	$(SUDO) systemctl restart $(SERVICE_NAME)
	@echo "✓ Serviço reiniciado. Estado: make status"

status:
	@echo "Serviço:   $$(systemctl is-active $(SERVICE_NAME) 2>/dev/null || echo 'inativo')"
	@echo "Boot:      $$(systemctl is-enabled $(SERVICE_NAME) 2>/dev/null || echo 'não habilitado')"
	@if systemctl is-active --quiet $(SERVICE_NAME) 2>/dev/null; then \
		curl -sf http://localhost:$(PORT)/health >/dev/null 2>&1 \
			&& echo "API health: OK (http://localhost:$(PORT))" \
			|| echo "API health: sem resposta (serviço ativo, aguardando subir)"; \
	fi
	@nvidia-smi --query-gpu=name,memory.used,memory.free --format=csv,noheader 2>/dev/null | awk '{print "GPU:       "$$0}'

# O unit usa StandardOutput=append:data/logs/qwen4-35b.log — o journal mostra
# apenas o ciclo de vida do serviço; o conteúdo completo fica em $(LOG).
logs:
	@echo "Acompanhando journal do serviço $(SERVICE_NAME) (Ctrl+C para sair)..."
	@echo "Log completo do vLLM: $(LOG)"
	$(SUDO) journalctl -u $(SERVICE_NAME) -f --no-pager

##############################################################################
# INSTALAÇÃO DO SERVIÇO
##############################################################################
# Instala o unit versionado no systemd. Usa install (e NÃO cp) de propósito: o
# destino hoje é um symlink quebrado (→ /root/qwen3/systemd/, diretório
# removido) e cp seguiria o symlink e falharia; install substitui o symlink
# por um arquivo regular.
install-service:
	$(SUDO) install -m 644 "$(SERVICE_UNIT)" "$(SERVICE_DEST)"
	@$(SUDO) systemctl daemon-reload
	# Sem enable de propósito: qwen38-27b (habilitado no boot) tem Conflicts= com este; ligue-o à mão com `make start`.
	@echo "✓ Unit '$(SERVICE_NAME)' instalado em $(SERVICE_DEST)"
	@echo "  (substitui o symlink quebrado — unit versionado em $(SERVICE_UNIT))"
	@echo "  Inicie com: make start   |   Estado: make status"

# Para, desabilita do boot e remove o unit instalado (o unit versionado no
# repo permanece intacto).
uninstall-service:
	@$(SUDO) systemctl stop $(SERVICE_NAME) 2>/dev/null || true
	@$(SUDO) systemctl disable $(SERVICE_NAME) 2>/dev/null || true
	@$(SUDO) rm -f "$(SERVICE_DEST)"
	@$(SUDO) systemctl daemon-reload
	@echo "✓ Serviço '$(SERVICE_NAME)' removido. Unit versionado no repo permanece."

##############################################################################
# DOCTOR (status somente-leitura do upstream: config + GPU + porta + /health)
##############################################################################
# O upstream tem scripts/hq-doctor.sh. Ele lê o .env do repo do vLLM, então
# passamos o .env da raiz via symlink temporário quando ele não existe lá.
doctor:
	@echo "Serviço:  $$(systemctl is-active $(SERVICE_NAME) 2>/dev/null)"
	@echo "Conflito: qwen38-27b = $$(systemctl is-active qwen38-27b 2>/dev/null)"
	@curl -s -m 5 http://localhost:$(PORT)/health -o /dev/null -w "Health:   %{http_code}\n" || true
	@curl -s -m 5 http://localhost:$(PORT)/v1/models | python3 -c "import json,sys; [print('Modelo:   %s (max_model_len=%s)' % (m['id'], m.get('max_model_len'))) for m in json.load(sys.stdin)['data']]" 2>/dev/null || true
	@grep -E '^(MODE|MML|SEQS|KVM|LOOKUP|LOW_RAM)=' "$(PROJECT_ROOT)/.env" 2>/dev/null | sed 's/^/  /' || true
	@nvidia-smi --query-gpu=index,memory.used,memory.total --format=csv,noheader

##############################################################################
# ROTAÇÃO DE LOGS (logrotate) — inclui o log do serviço vLLM
##############################################################################
# O unit do vLLM faz append em data/logs/qwen4-35b.log, que cresce sem limite
# (151 MB em ~1 dia de uso). A rotação usa copytruncate para não derrubar o
# serviço (o unit reabre o arquivo pelo append, mas com copytruncate não precisa).
install-logrotate:
	@sed "s|__PROJECT_ROOT__|$(PROJECT_ROOT)|g" \
		"$(PROJECT_ROOT)/infra/logrotate/qwen-logs" \
		| $(SUDO) tee "$(LOGROTATE_DEST)" > /dev/null
	@$(SUDO) logrotate --debug "$(LOGROTATE_DEST)" >/dev/null 2>&1 \
		&& echo "✓ logrotate instalado e validado em $(LOGROTATE_DEST)." \
		|| echo "✓ logrotate instalado em $(LOGROTATE_DEST) (valide com: logrotate --debug $(LOGROTATE_DEST))."

uninstall-logrotate:
	@$(SUDO) rm -f "$(LOGROTATE_DEST)"
	@echo "✓ logrotate removido ($(LOGROTATE_DEST))."

##############################################################################
# PLAYGROUND (docker compose raiz — container vllm-playground, UI em :7860)
##############################################################################
playground-up:
	@echo "Subindo playground vLLM (container 'vllm-playground', UI em :7860)..."
	docker compose -f "$(COMPOSE_PLAYGROUND)" up -d

playground-down:
	@echo "Parando playground vLLM..."
	docker compose -f "$(COMPOSE_PLAYGROUND)" down

playground-logs:
	@echo "Acompanhando logs do playground (Ctrl+C para sair)..."
	docker compose -f "$(COMPOSE_PLAYGROUND)" logs -f

playground-build:
	@echo "Construindo imagem do playground..."
	docker compose -f "$(COMPOSE_PLAYGROUND)" build

##############################################################################
# LITELLM (docker compose em infra/litellm — proxy em :4000)
##############################################################################
# O compose exige ${POSTGRES_PASSWORD:?} e env_file: .env — sem o arquivo ele
# falha de forma confusa. Checamos antes com erro claro.
litellm-start:
	@if [ ! -f "$(LITELLM_ENV)" ]; then \
		echo ""; \
		echo "  ERRO: $(LITELLM_ENV) não existe."; \
		echo "  Crie infra/litellm/.env com POSTGRES_PASSWORD (o compose exige a variável)."; \
		echo "  Exemplo:"; \
		echo "    POSTGRES_PASSWORD=<senha-forte>"; \
		echo ""; \
		exit 1; \
	fi
	@echo "Subindo LiteLLM (proxy em :4000 + Postgres)..."
	docker compose -f "$(COMPOSE_LITELLM)" up -d

litellm-stop:
	@echo "Parando LiteLLM..."
	docker compose -f "$(COMPOSE_LITELLM)" down

##############################################################################
# VALIDAÇÃO OFFLINE (não existe tests/ na raiz — roda sem servidor)
##############################################################################
# Verifica os paths críticos da stack e a integridade dos JSONs versionados.
test:
	@echo "Validando stack vLLM (offline)..."
	@test -x "$(PROJECT_ROOT)/scripts/start_qwen4.sh" \
		&& echo "  ✓ scripts/start_qwen4.sh (executável)" \
		|| { echo "  ✗ scripts/start_qwen4.sh ausente ou sem permissão de execução"; exit 1; }
	@test -f "$(MODEL)/config.json" \
		&& echo "  ✓ checkpoint $(MODEL)" \
		|| { echo "  ✗ checkpoint ausente em $(MODEL) (make setup-model)"; exit 1; }
	@test -x "$(VENV)/bin/vllm" \
		&& echo "  ✓ venv $(VENV)" \
		|| { echo "  ✗ venv ausente em $(VENV) (make setup-venv)"; exit 1; }
	@test -f "$(SERVICE_UNIT)" \
		&& echo "  ✓ $(SERVICE_UNIT)" \
		|| { echo "  ✗ $(SERVICE_UNIT) ausente"; exit 1; }
	@test -f "$(COMPOSE_PLAYGROUND)" \
		&& echo "  ✓ $(COMPOSE_PLAYGROUND)" \
		|| { echo "  ✗ $(COMPOSE_PLAYGROUND) ausente"; exit 1; }
	@test -f "$(COMPOSE_LITELLM)" \
		&& echo "  ✓ $(COMPOSE_LITELLM)" \
		|| { echo "  ✗ $(COMPOSE_LITELLM) ausente"; exit 1; }
	@for f in .opencode/opencode.json infra/opencode/config.json data/vllm-playground/instances.json; do \
		if python3 -m json.tool "$(PROJECT_ROOT)/$$f" >/dev/null 2>&1; then \
			echo "  ✓ $$f (JSON válido)"; \
		else \
			echo "  ✗ $$f (JSON inválido)"; exit 1; \
		fi; \
	done
	@echo "  ✓ Validação offline OK — stack pronta"

##############################################################################
# SETUP (idempotente; engine, venv e pesos ficam fora do git, em /root/qwen-assets)
##############################################################################
setup: setup-env setup-venv setup-model setup-service

# .env do systemd a partir do exemplo versionado (não sobrescreve).
setup-env:
	@test -f "$(PROJECT_ROOT)/.env" \
		&& echo "  ✓ .env já existe, pulando" \
		|| { cp "$(PROJECT_ROOT)/env-examples/1xGPU-qwen4-35b-mtp/.env.example" "$(PROJECT_ROOT)/.env"; echo "  ✓ .env criado a partir do exemplo"; }

# venv uv + vLLM 0.35 nightly + patches (qwen4/install.sh do upstream, ~7 min).
setup-venv:
	@test -x "$(VENV)/bin/vllm" \
		&& echo "  ✓ venv $(VENV) já existe, pulando" \
		|| { cd "$(ENGINE)" && VENV="$(VENV)" bash qwen4/install.sh; }

# Checkpoint publicado (41 GB). O HF limita requisições sem token: se der 429, use HF_TOKEN.
setup-model:
	@test -f "$(MODEL)/config.json" \
		&& echo "  ✓ checkpoint já baixado, pulando" \
		|| HF_HUB_ENABLE_HF_TRANSFER=1 "$(VENV)/bin/hf" download syvai/Qwen4-35B-A3B-HyperQwen --local-dir "$(MODEL)"

setup-service:
	@$(MAKE) install-service

##############################################################################
# HELP
##############################################################################
help:
	@echo ""
	@echo "  Qwen4-35B-A3B — stack vLLM (servidor systemd + playground + LiteLLM)"
	@echo ""
	@echo "  SETUP:"
	@echo "  make setup              .env → venv → checkpoint → service"
	@echo ""
	@echo "  SERVIDOR (systemd qwen4-35b, 1x 3090 + MTP, porta 18020):"
	@echo "  make start              Inicia (o unit tem Conflicts= com qwen38-27b: parou o outro)"
	@echo "  make stop               Para o serviço"
	@echo "  make restart            Reinicia o serviço"
	@echo "  make status             Estado + API health + VRAM"
	@echo "  make logs               Acompanha journal do serviço (Ctrl+C)"
	@echo ""
	@echo "  INSTALAÇÃO DO SERVIÇO:"
	@echo "  make install-service    Instala o unit versionado"
	@echo "  make uninstall-service  Para, desabilita e remove o unit"
	@echo ""
	@echo "  ROTAÇÃO DE LOGS:"
	@echo "  make install-logrotate / uninstall-logrotate"
	@echo ""
	@echo "  DIAGNÓSTICO:"
	@echo "  make doctor             Serviço + health + modelo servido + config + GPU (read-only)"
	@echo ""
	@echo "  PLAYGROUND (UI em :7860):  make playground-up | playground-down | playground-logs | playground-build"
	@echo "  LITELLM (proxy em :4000):  make litellm-start | litellm-stop"
	@echo "  VALIDAÇÃO:                 make test"
	@echo ""
	@echo "  API: http://localhost:18020/v1 (model qwen4)  |  Log do vLLM: $(LOG)"
	@echo ""
