# Sincronização via Google Drive

O Acervo H&C usa OAuth 2.0 (PKCE + redirecionamento loopback) para gravar um
único arquivo de backup na pasta privada `appDataFolder` do Google Drive. O
login abre o navegador do sistema e o app escuta `http://127.0.0.1:<porta>`.

## Por que o Client Secret é pedido

O endpoint de token do Google **exige `client_secret` em clientes do tipo
"App para computador" (Desktop), mesmo com PKCE**. PKCE não substitui o secret
no Google (diferente de Microsoft/Okta). Como o app se distribui para desktop e
mobile, o segredo não é confidencial de verdade — o Google também não o trata
assim ("in this context, the client secret is obviously not treated as a
secret"). O que protege o fluxo é o PKCE + loopback.

Além disso, desde 2025 o Console **só mostra o secret uma vez**, na criação do
cliente. Por isso o fluxo antigo pedia os dois valores em cada dispositivo.

## Forma recomendada: credenciais embutidas no build

Crie **um** cliente OAuth do tipo *Desktop app* e embuta as credenciais no
build. Qualquer dispositivo que instalar esse build conecta com um toque.

```bash
cp secrets/google_oauth.env.example secrets/google_oauth.env
# edite secrets/google_oauth.env com client_id e client_secret
./apk.sh        # ou linux.sh / windows.sh / dmg.sh / ipa.sh
```

Os scripts `apk.sh`, `linux.sh`, `windows.sh`, `dmg.sh`, `ipa.sh` e `pkg.sh`
leem `secrets/google_oauth.env` (que está no `.gitignore`) e passam:

```
--dart-define=GOOGLE_OAUTH_CLIENT_ID=...
--dart-define=GOOGLE_OAUTH_CLIENT_SECRET=...
```

Para builds manuais:

```bash
flutter build apk --split-per-abi \
  --dart-define=GOOGLE_OAUTH_CLIENT_ID=... \
  --dart-define=GOOGLE_OAUTH_CLIENT_SECRET=...
```

## Forma alternativa: importar no dispositivo

Em `Configurações → Nuvem → Credenciais OAuth do Google`:

* **Importar arquivo .json**: selecione o `client_secret_*.json` baixado do
  Console.
* **Colar JSON**: cole o conteúdo do arquivo no campo de colagem.
* Ou digite o Client ID (`...apps.googleusercontent.com`) e o Client Secret
  (`GOCSPX-...`).

O app valida que os dois valores estão presentes antes de abrir o navegador,
para não falhar com o erro cru `client_secret is missing`.

## Perdi o secret

Ele não pode ser exibido de novo, mas **pode ser recriado** sem invalidar o
antigo: Console → *Google Auth Platform → Clients* → seu cliente →
*Adicionar chave secreta*. Copie o novo valor (`GOCSPX-...`) e use-o no app.
Os secrets antigos continuam válidos, então dispositivos já configurados não
quebram.

## Dicas

* Use o escopo `drive.appdata` (já configurado) — o backup fica em uma pasta
  oculta da sua conta e o app não enxerga o resto do Drive.
* Se a tela de consentimento estiver em **Testing**, os refresh tokens expiram
  em 7 dias e o app vai pedir login de novo. Publique o app (produção) para
  manter a sessão.
* O tipo do cliente precisa ser **Desktop app**. Clientes do tipo *Web* exigem
  `redirect_uri` fixo e não aceitam a porta aleatória do loopback.
