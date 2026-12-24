# Fusion — Source Code

Código-fonte do site **Fusion**, desenvolvido em Laravel/PHP para gerenciamento e integração de serviços relacionados a servidores de CS:GO.

> Este repositório disponibiliza o código da aplicação. Ele não inclui, por padrão, as credenciais, bancos de dados externos, servidores de jogo, arquivos de demonstração, bots ou serviços de terceiros necessários para reproduzir toda a infraestrutura original.

## Visão geral

A aplicação contém módulos para:

- Autenticação de usuários por Steam.
- Perfis, rankings e informações de servidores.
- Área administrativa e gerenciamento de produtos VIP.
- Cupons promocionais e fluxo de checkout.
- Integração de pagamentos com Mercado Pago e webhooks.
- Integração com Discord, incluindo autenticação e sincronização.
- Fusion Skins: catálogo, loadouts e sincronização com o servidor.
- Fusion Competitive: filas, partidas, grupos, ready check e veto de mapas.
- Consulta de servidores e comunicação com APIs de servidor.
- Gerenciamento e sincronização de demos GOTV via FTP.
- Integrações com bancos de dados externos utilizados pelos serviços de jogo.

A disponibilidade de cada módulo depende das respectivas configurações e serviços externos.

## Tecnologias

| Tecnologia | Requisito identificado |
|---|---|
| PHP | 8.3 ou superior |
| Laravel | 13.x |
| Composer | Versão compatível com o projeto |
| Node.js / npm | Necessários para compilar os assets do Vite |
| MySQL / MariaDB | Banco principal e bancos externos, quando utilizados |
| Extensão PHP PDO MySQL | Necessária para conexões MySQL |

Habilite também as extensões PHP exigidas pelo Laravel e pelas dependências do Composer, incluindo `ctype`, `curl`, `dom`, `fileinfo`, `mbstring`, `openssl`, `pdo`, `pdo_mysql`, `tokenizer`, `xml` e `bcmath` quando exigida pelo ambiente.

## Pré-requisitos

Antes de instalar, tenha disponível:

1. PHP 8.3+ com as extensões necessárias.
2. Composer.
3. Node.js e npm.
4. MySQL ou MariaDB.
5. Git.
6. Acesso às credenciais dos serviços externos que pretende utilizar.

Para utilizar somente a estrutura básica, configure primeiro o banco principal. Os bancos de dados externos são necessários apenas para os módulos que dependem deles.

## Instalação local

### 1. Clonar o repositório

```bash
git clone https://github.com/SEU-USUARIO/SEU-REPOSITORIO.git
cd SEU-REPOSITORIO
```

### 2. Instalar dependências PHP

```bash
composer install
```

### 3. Instalar dependências do frontend

```bash
npm install
```

### 4. Criar o arquivo de ambiente

Linux/macOS:

```bash
cp .env.example .env
```

Windows PowerShell:

```powershell
Copy-Item .env.example .env
```

### 5. Configurar o ambiente

Edite o arquivo `.env` e informe, no mínimo, os dados da aplicação e do banco principal:

```dotenv
APP_NAME="Fusion"
APP_ENV=local
APP_KEY=
APP_DEBUG=true
APP_URL=http://127.0.0.1:8000
APP_TIMEZONE=America/Sao_Paulo

DB_CONNECTION=mysql
DB_HOST=127.0.0.1
DB_PORT=3306
DB_DATABASE=site_fusion
DB_USERNAME=root
DB_PASSWORD=sua_senha
```

Crie previamente o banco de dados `site_fusion` (ou utilize o nome definido em `DB_DATABASE`) com charset `utf8mb4`.

**Nunca use `APP_DEBUG=true` em produção.** Em produção, utilize `APP_ENV=production`, `APP_DEBUG=false`, HTTPS e credenciais exclusivas para o ambiente.

### 6. Gerar a chave da aplicação

```bash
php artisan key:generate
```

Não reutilize a chave de outro ambiente. Não publique o valor de `APP_KEY`.

### 7. Executar as migrations

```bash
php artisan migrate
```

As migrations do Laravel criam as tabelas da aplicação no banco principal. Elas não substituem a instalação ou a configuração dos bancos externos de plugins e servidores de jogo.

Não execute migrations em bancos de produção sem revisar previamente o impacto.

### 8. Criar o link de armazenamento

```bash
php artisan storage:link
```

### 9. Compilar os arquivos frontend

Para desenvolvimento:

```bash
npm run dev
```

Para gerar os assets de produção:

```bash
npm run build
```

### 10. Iniciar a aplicação

Em outro terminal:

```bash
php artisan serve
```

Acesse:

```text
http://127.0.0.1:8000
```

Para desenvolvimento, mantenha o Vite (`npm run dev`) em execução enquanto trabalha nos assets.

## Integrações externas

O arquivo `.env.example` documenta variáveis para integrações adicionais. Preencha somente as integrações que você realmente configurar.

### Steam

Variáveis principais:

- `STEAM_API_KEY`
- `STEAM_API_KEY_SECRET`
- `STEAM_REDIRECT_URI`

Configure as chaves no painel de desenvolvedor da Steam e registre a URL de callback correspondente ao seu domínio. A URL configurada no provedor precisa coincidir com a utilizada pela aplicação.

### Discord

Variáveis principais:

- `DISCORD_CLIENT_ID`
- `DISCORD_CLIENT_SECRET`
- `DISCORD_REDIRECT_URI`
- `DISCORD_BOT_TOKEN`
- `DISCORD_GUILD_ID`
- `DISCORD_VIP_PRATA_ROLE_ID`
- `DISCORD_VIP_DIAMANTE_ROLE_ID`
- `DISCORD_WEBHOOK_URL`
- `DISCORD_WEBHOOK_REPORTS_URL`

Crie e configure a aplicação/bot no Discord Developer Portal. Convide o bot para o servidor com as permissões necessárias e configure as URLs de callback.

### Mercado Pago

Variáveis principais:

- `MERCADOPAGO_ACCESS_TOKEN`
- `MERCADOPAGO_PUBLIC_KEY`
- `MERCADOPAGO_WEBHOOK_SECRET`

Configure as credenciais e o webhook no painel do Mercado Pago. Use credenciais de teste durante o desenvolvimento e credenciais de produção somente no ambiente publicado.

### Bancos de dados de servidores e plugins

O projeto define conexões adicionais no `config/database.php`. Elas podem ser necessárias para rankings, skins, agentes, music kits, bans, VIPs e recursos competitivos.

Variáveis utilizadas:

| Conexão | Variáveis |
|---|---|
| Fusion Competitive | `PLUGIN_DB_HOST`, `PLUGIN_DB_PORT`, `PLUGIN_DB_DATABASE`, `PLUGIN_DB_USERNAME`, `PLUGIN_DB_PASSWORD` |
| Banco de jogo | `DB_GAME_HOST`, `DB_GAME_PORT`, `DB_GAME_DATABASE`, `DB_GAME_USERNAME`, `DB_GAME_PASSWORD` |
| Agentes | `DB_AGENTS_HOST`, `DB_AGENTS_PORT`, `DB_AGENTS_DATABASE`, `DB_AGENTS_USERNAME`, `DB_AGENTS_PASSWORD` |
| Music Kits | `DB_MUSICKIT_HOST`, `DB_MUSICKIT_PORT`, `DB_MUSICKIT_DATABASE`, `DB_MUSICKIT_USERNAME`, `DB_MUSICKIT_PASSWORD` |
| BaseBans | `DB_BHOST`, `DB_BPORT`, `DB_BDATABASE`, `DB_BUSERNAME`, `DB_BPASSWORD` |
| CS:GO | `DB_CSGO_HOST`, `DB_CSGO_PORT`, `DB_CSGO_DATABASE`, `DB_CSGO_USERNAME`, `DB_CSGO_PASSWORD` |
| VIPs | `VIPS_DB_HOST`, `VIPS_DB_PORT`, `VIPS_DB_DATABASE`, `VIPS_DB_USERNAME`, `VIPS_DB_PASSWORD` |

Esses bancos podem pertencer a plugins ou serviços independentes. O código-fonte do site não garante que os respectivos schemas estejam disponíveis neste repositório. Obtenha os schemas e as permissões com os projetos que fornecem esses bancos.

### Servidor CS:GO e API

Variáveis relevantes:

- `CSGO_SERVER_IP`
- `CSGO_SERVER_PORT`
- `CSGO_RCON_PASSWORD`
- `SERVER_SECRET`
- `CS_SERVER_API_URL`
- `CS_SERVER_API_KEY`

Configure os endereços, tokens e senhas de acordo com o servidor e com o plugin/API instalado nele. Gere segredos fortes e diferentes para cada ambiente.

### Demos GOTV via FTP

Variáveis relevantes:

- `GOTV_FTP_HOST`, `GOTV_FTP_PORT`, `GOTV_FTP_USERNAME`, `GOTV_FTP_PASSWORD`, `GOTV_FTP_ROOT`, `GOTV_FTP_SSL`
- `GOTV_DEMO_MIN_AGE`, `GOTV_DEMO_MAX_PER_RUN`
- `GOTV2_FTP_HOST`, `GOTV2_FTP_PORT`, `GOTV2_FTP_USERNAME`, `GOTV2_FTP_PASSWORD`, `GOTV2_FTP_ROOT`, `GOTV2_FTP_SSL`
- `GOTV2_DEMO_MIN_AGE`, `GOTV2_DEMO_MAX_PER_RUN`

Configure as contas FTP com acesso restrito aos diretórios de demos. Não conceda acesso desnecessário ao restante do servidor.

### Cloudflare R2

Variáveis relevantes:

- `R2_ACCESS_KEY_ID`
- `R2_SECRET_ACCESS_KEY`
- `R2_BUCKET`
- `R2_ENDPOINT`
- `R2_URL`

Configure um bucket e credenciais com permissões mínimas necessárias. Não publique as chaves.

## Processos em segundo plano

O projeto utiliza filas e tarefas agendadas. Para testar o processamento de filas:

```bash
php artisan queue:work
```

O agendador Laravel está definido em `routes/console.php`. Entre as tarefas registradas estão a sincronização periódica de demos GOTV e a limpeza diária de demos antigas.

Em produção, configure o cron do servidor para executar o scheduler do Laravel a cada minuto:

```cron
* * * * * cd /caminho/absoluto/do/projeto && php artisan schedule:run >> /dev/null 2>&1
```

Ajuste o caminho e o executável PHP para o seu servidor. Configure também um processo persistente para `php artisan queue:work` usando Supervisor ou um gerenciador de processos equivalente, caso os módulos que você habilitar dependam de filas.

## Comandos úteis

```bash
# Limpar caches da aplicação
php artisan optimize:clear

# Verificar rotas registradas
php artisan route:list

# Executar migrations pendentes
php artisan migrate

# Executar testes
php artisan test

# Gerar assets para produção
npm run build
```

## Publicação em produção

Para publicar o site:

1. Utilize um servidor compatível com PHP 8.3+ e configure o PHP-FPM ou servidor equivalente.
2. Aponte o document root do domínio para a pasta `public/`, nunca para a raiz do projeto.
3. Configure o `.env` com credenciais próprias de produção.
4. Configure o banco principal e os bancos externos necessários.
5. Instale as dependências com `composer install --no-dev --optimize-autoloader`.
6. Gere os assets com `npm ci && npm run build` (se o ambiente de build possuir `package-lock.json`; caso contrário, utilize `npm install`).
7. Execute `php artisan migrate --force` após backup e revisão das migrations.
8. Execute `php artisan storage:link`.
9. Garanta permissão de escrita em `storage/` e `bootstrap/cache/`.
10. Configure cron, filas, HTTPS, backups e monitoramento.
11. Execute `php artisan optimize` depois de validar as configurações.

Nunca disponibilize `.env`, `vendor/`, `node_modules/`, logs, dumps de banco ou arquivos privados pelo servidor web.

## Segurança — leia antes de publicar

Antes de enviar o projeto ao GitHub:

- Confirme que `.env` está ignorado pelo Git e não está versionado.
- Revise `.env.example`: ele deve conter somente valores vazios ou exemplos fictícios. Remova chaves, tokens, senhas, APP_KEY e segredos que tenham sido usados de verdade.
- Revise `config/database.php` e todos os arquivos de configuração/código. Credenciais não devem existir como valores padrão no código.
- Se alguma credencial real já foi incluída em um commit, apenas apagar o arquivo no commit seguinte não resolve: revogue/rotacione a credencial e avalie limpar o histórico Git.
- Não envie dumps de bancos, arquivos `.sql`, dados de usuários, logs, demos privadas ou arquivos de produção.
- Use contas de banco com privilégios mínimos.
- Mantenha `APP_DEBUG=false` em produção.

**Atenção:** o pacote fornecido para análise contém um `.env` e o `.env.example` possui valores que precisam ser revisados. Também foram encontrados valores de senha padrão diretamente em `config/database.php`. Não publique o repositório antes de remover esses valores do código e rotacionar qualquer credencial que seja real. O `.gitignore` já lista `.env` e `vendor/`, mas isso não protege arquivos que já tenham sido adicionados ao histórico do Git.

## Estrutura do projeto

```text
app/
  Competitive/       # Módulo competitivo
  Http/              # Controllers, middleware e camada HTTP
  Models/             # Models da aplicação
  Console/            # Comandos de console
config/               # Configurações e conexões
database/
  migrations/         # Migrations do banco principal
  seeders/            # Seeders
public/               # Ponto de entrada público
resources/            # Views, CSS e JavaScript
routes/
  web.php             # Rotas web
  api.php             # Rotas de API
  console.php         # Agendamento de tarefas
storage/              # Logs, cache e arquivos gerados
tests/                # Testes automatizados
```

## Contribuição

Contribuições podem ser feitas por meio de Fork e Pull Request. Antes de enviar alterações:

1. Crie uma branch para sua alteração.
2. Descreva o problema ou funcionalidade implementada.
3. Teste o fluxo afetado.
4. Não inclua credenciais, dados privados ou arquivos gerados.

## Licença e uso

Consulte o arquivo `LICENSE` deste repositório. Se não houver um arquivo de licença, o código não deve ser presumido como livre para redistribuição, modificação ou uso comercial. Defina e publique uma licença antes de anunciar permissões de reutilização.

---

**Fusion — Source Code**

Projeto disponibilizado para fins de estudo, desenvolvimento e colaboração, respeitando as dependências, credenciais e licenças de terceiros.
