# Sure no Kubernetes (`node2`)

Manifestos Kustomize enxutos para rodar o [Sure](https://github.com/we-promise/sure) no namespace `sure` (fixado no `node2`), reutilizando o PostgreSQL (`pgvector/pgvector:pg17`) e o Redis (`redis:7-alpine`, DB `2`) do namespace `messaging-dev`.

## Aplicar / Atualizar no cluster

```bash
kubectl apply -k k8s/
```

- Copie `k8s/ingress.yaml.example` para `k8s/ingress.yaml` com seu domínio (o arquivo `k8s/ingress.yaml` fica fora do Git via `.gitignore`).
- Os secrets (`sure-secrets` com `SECRET_KEY_BASE`, `ACTIVE_RECORD_ENCRYPTION_*`, `POSTGRES_PASSWORD`, `MCP_API_TOKEN`, `MCP_USER_EMAIL`, `APP_DOMAIN`, `ALLOWED_HOSTS` e `ghcr-registry-key`) ficam apenas no cluster e nunca devem ser commitados neste repositório.

## Fluxo de customização (fork `SebstnRodri/sure`)

1. Faça suas alterações na branch `custom` e envie para o GitHub:
   ```bash
   git push origin custom
   ```
   O workflow `.github/workflows/build-custom.yml` compila para `linux/amd64` e publica em `ghcr.io/sebstnrodri/sure:custom` (e `:sha-<commit>`).
2. No arquivo `k8s/kustomization.yaml`, troque o bloco `images` para apontar para o fork:
   ```yaml
   images:
     - name: ghcr.io/we-promise/sure
       newName: ghcr.io/sebstnrodri/sure
       newTag: custom
   ```
3. Reaplique e reinicie os workloads:
   ```bash
   kubectl apply -k k8s/
   kubectl rollout restart deployment/sure-web deployment/sure-worker -n sure
   ```

## Sincronizar `main` com o upstream

```bash
git fetch upstream
git checkout main
git merge --ff-only upstream/main
git push origin main

git checkout custom
git rebase main
```

## Pós-instalação (Segurança)

Após acessar sua instância e criar sua primeira conta, feche o cadastro público alterando `ONBOARDING_STATE` para `"closed"` (ou `"invite_only"`) em `k8s/configmap.yaml` (e aplicando `kubectl apply -k k8s/`) ou diretamente na tela de **Self-Hosting** do Sure.
