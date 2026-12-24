#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>
#include <sdktools>
#include <cstrike>
#include <ripext>

#define PLUGIN_VERSION "1.7.1"
#define MAX_ROSTER 10

ConVar g_cvApiUrl;
ConVar g_cvServerToken;
ConVar g_cvMatchCode;
ConVar g_cvHeartbeatInterval;

// ConVars do Banco de Dados MySQL
ConVar g_cvDbEnabled;
ConVar g_cvDbConfig;

// ConVars do Sistema de Elo
ConVar g_cvEloEnabled;
ConVar g_cvEloDefault;
ConVar g_cvEloMin;
ConVar g_cvEloKBase;
ConVar g_cvEloKPlacement;
ConVar g_cvEloPlacementMatches;
ConVar g_cvEloPerfWeight;
ConVar g_cvEloMovWeight;

// Estado do Banco de Dados MySQL
Database g_hDb = null;
bool g_bDbConnecting = false;
bool g_bDbTablesReady = false;
bool g_bDbMatchSaved = false;

bool g_bMatchActive = false;
bool g_bMatchLive = false;
bool g_bResultSubmitted = false;
bool g_bSidesSwapped = false;
bool g_bFetchingManifest = false;
bool g_bEloCalculated = false;

int g_iManifestRetries = 0;

char g_sPendingMatchCode[64];
char g_sCurrentMatchCode[64];
char g_sTargetMap[64];
char g_sTeamAName[64];
char g_sTeamBName[64];
char g_sServerPassword[64];

int g_iConnectTimeout = 180;
int g_iNoShowDeadline = 0;
int g_iInitialTeamASide = CS_TEAM_CT;
int g_iInitialTeamBSide = CS_TEAM_T;
int g_iTeamASide = CS_TEAM_CT;
int g_iTeamBSide = CS_TEAM_T;

Handle g_hNoShowTimer = null;
Handle g_hHeartbeatTimer = null;
Handle g_hTeamEnforceTimer = null;

// Cache de indice do roster por slot de cliente
int g_iClientRosterIndex[MAXPLAYERS + 1];

// Estrutura persistente do roster (sobrevive a disconnect/reconnect e changelevel via RCON)
int g_iRosterCount = 0;
int g_iRosterAccountId[MAX_ROSTER];
int g_iRosterCustomSide[MAX_ROSTER];        // 0 = usa lado do time A/B; CS_TEAM_T ou CS_TEAM_CT se vier explicito
char g_sRosterRawId[MAX_ROSTER][32];        // ID original recebido do portal
char g_sRosterSteamId64[MAX_ROSTER][32];    // 7656119...
char g_sRosterSteam1_0[MAX_ROSTER][32];     // STEAM_1:0:Z
char g_sRosterSteam1_1[MAX_ROSTER][32];     // STEAM_1:1:Z
char g_sRosterSteam0_0[MAX_ROSTER][32];     // STEAM_0:0:Z
char g_sRosterSteam0_1[MAX_ROSTER][32];     // STEAM_0:1:Z
char g_sRosterSteam2_1[MAX_ROSTER][32];     // STEAM_1:Y:Z (formato real do AccountID)
char g_sRosterSteam2_0[MAX_ROSTER][32];     // STEAM_0:Y:Z (formato real do AccountID)
char g_sRosterSteam3[MAX_ROSTER][32];       // [U:1:AccountID]
char g_sRosterName[MAX_ROSTER][64];
char g_sRosterTeam[MAX_ROSTER][4];          // "A" ou "B"
bool g_bRosterConnected[MAX_ROSTER];
bool g_bRosterApiHasElo[MAX_ROSTER];

// Estatisticas da partida por jogador do roster
int g_iStatKills[MAX_ROSTER];
int g_iStatDeaths[MAX_ROSTER];
int g_iStatAssists[MAX_ROSTER];
int g_iStatHeadshots[MAX_ROSTER];
int g_iStatMvps[MAX_ROSTER];
int g_iStatDamage[MAX_ROSTER];

// Dados competitivos de Elo por jogador do roster
int g_iRosterElo[MAX_ROSTER];
int g_iRosterMatchesPlayed[MAX_ROSTER];
int g_iRosterEloDelta[MAX_ROSTER];
int g_iRosterEloAfter[MAX_ROSTER];
float g_fRosterPerfRating[MAX_ROSTER];

float g_fTeamAAvgElo = 1000.0;
float g_fTeamBAvgElo = 1000.0;
float g_fTeamAWinProb = 0.5;

public Plugin myinfo =
{
    name = "FUSION Competitive Match Controller",
    author = "FUSION Network",
    description = "Orquestra partidas competitivas, whitelist SteamID 4 variantes, trava TR/CT, Elo e MySQL",
    version = PLUGIN_VERSION,
    url = "https://fusioncsgoservidores.uk"
};

public void OnPluginStart()
{
    for (int i = 0; i <= MaxClients; i++)
    {
        g_iClientRosterIndex[i] = -1;
    }

    g_cvApiUrl = CreateConVar(
        "sm_fusion_api_url",
        "https://fusioncsgoservidores.uk/api/competitive/v1",
        "URL base da API competitiva do portal FUSION"
    );

    g_cvServerToken = CreateConVar(
        "sm_fusion_server_token",
        "",
        "Token de autenticacao individual do servidor gerado em /competitivo/admin",
        FCVAR_PROTECTED
    );

    g_cvMatchCode = CreateConVar(
        "sm_fusion_match_code",
        "",
        "Codigo da partida ativa atribuida via RCON",
        FCVAR_DONTRECORD
    );
    g_cvMatchCode.AddChangeHook(OnMatchCodeConVarChanged);

    g_cvHeartbeatInterval = CreateConVar(
        "sm_fusion_heartbeat_interval",
        "30.0",
        "Intervalo em segundos para envio de heartbeat ao portal",
        _,
        true,
        10.0,
        true,
        120.0
    );

    // Configuracoes MySQL
    g_cvDbEnabled = CreateConVar(
        "sm_fusion_db_enabled",
        "1",
        "Ativa (1) ou desativa (0) o salvamento de estatisticas e Elo no MySQL",
        _,
        true,
        0.0,
        true,
        1.0
    );

    g_cvDbConfig = CreateConVar(
        "sm_fusion_db_config",
        "fusion_competitive",
        "Nome da configuracao MySQL em addons/sourcemod/configs/databases.cfg"
    );

    // Configuracoes do Sistema de Elo
    g_cvEloEnabled = CreateConVar(
        "sm_fusion_elo_enabled",
        "1",
        "Ativa (1) ou desativa (0) o calculo e exibicao de Elo competitivo",
        _,
        true,
        0.0,
        true,
        1.0
    );

    g_cvEloDefault = CreateConVar(
        "sm_fusion_elo_default",
        "1000",
        "Elo inicial padrao caso a API/MySQL nao tenha registro previo",
        _,
        true,
        100.0,
        true,
        5000.0
    );

    g_cvEloMin = CreateConVar(
        "sm_fusion_elo_min",
        "100",
        "Piso minimo de Elo permitido (evita Elo negativo ou zerado)",
        _,
        true,
        0.0,
        true,
        2000.0
    );

    g_cvEloKBase = CreateConVar(
        "sm_fusion_elo_k_base",
        "24.0",
        "Fator K padrao para jogadores calibrados",
        _,
        true,
        4.0,
        true,
        100.0
    );

    g_cvEloKPlacement = CreateConVar(
        "sm_fusion_elo_k_placement",
        "40.0",
        "Fator K acelerado para jogadores em partidas de calibracao (MD10)",
        _,
        true,
        8.0,
        true,
        120.0
    );

    g_cvEloPlacementMatches = CreateConVar(
        "sm_fusion_elo_placement_matches",
        "10",
        "Quantidade de partidas iniciais com calibracao acelerada",
        _,
        true,
        0.0,
        true,
        50.0
    );

    g_cvEloPerfWeight = CreateConVar(
        "sm_fusion_elo_perf_weight",
        "0.25",
        "Peso da performance individual (Rating/ADR/K/D/MVP) no delta de Elo (0.0 a 0.5)",
        _,
        true,
        0.0,
        true,
        0.50
    );

    g_cvEloMovWeight = CreateConVar(
        "sm_fusion_elo_mov_weight",
        "0.25",
        "Bonus maximo pela diferenca de placar (Margin of Victory) (0.0 a 0.5)",
        _,
        true,
        0.0,
        true,
        0.50
    );

    RegServerCmd("sm_fusion_load_match", Cmd_LoadMatch, "Carrega manifesto de partida: sm_fusion_load_match <match_code>");
    RegServerCmd("fusion_match_load", Cmd_LoadMatch, "Alias RCON para carregar partida");
    RegServerCmd("fusion_comp_load", Cmd_LoadMatch, "Alias RCON para carregar partida");

    RegServerCmd("sm_fusion_reset_match", Cmd_ResetMatch, "Encerra, bloqueia senha e limpa o estado competitivo");
    RegServerCmd("fusion_comp_reset", Cmd_ResetMatch, "Alias RCON para encerrar e limpar estado competitivo");
    RegServerCmd("sm_fusion_surrender", Cmd_SurrenderMatch, "Encerra partida por rendicao: sm_fusion_surrender <A|B>");
    RegServerCmd("sm_fusion_kick_all", Cmd_KickAll, "Expulsa todos os jogadores conectados");
    RegServerCmd("sm_fusion_force_live", Cmd_ForceLive, "Forca o inicio ao vivo da partida imediatamente");
    RegServerCmd("sm_fusion_steamid", Cmd_CalcSteamId, "Calcula todos os formatos de SteamID: sm_fusion_steamid <steamid>");
    RegServerCmd("sm_fusion_status", Cmd_MatchStatus, "Exibe diagnostico da partida, lados TR/CT, Elo, MySQL e roster");
    RegServerCmd("sm_fusion_elo_preview", Cmd_EloPreview, "Simula e exibe no console o calculo atual de Elo da partida");
    RegServerCmd("sm_fusion_db_status", Cmd_DbStatus, "Exibe o status da conexao MySQL e tabelas competitivas");
    RegServerCmd("sm_fusion_db_reconnect", Cmd_DbReconnect, "Forca reconexao com o banco de dados MySQL");

    // Comandos de jogador no chat (!elo, !rank, !level, !stats)
    RegConsoleCmd("sm_elo", Cmd_PlayerElo, "Exibe seu Elo atual, KDR e estatisticas competitivas");
    RegConsoleCmd("sm_rank", Cmd_PlayerElo, "Exibe seu Elo atual, KDR e estatisticas competitivas");
    RegConsoleCmd("sm_level", Cmd_PlayerElo, "Exibe seu Elo atual, KDR e estatisticas competitivas");
    RegConsoleCmd("sm_stats", Cmd_PlayerElo, "Exibe seu Elo atual, KDR e estatisticas competitivas");

    // Bloqueia todos os comandos de selecao/troca de time no CS:GO
    AddCommandListener(Listener_TeamCommands, "jointeam");
    AddCommandListener(Listener_TeamCommands, "joingame");
    AddCommandListener(Listener_TeamCommands, "autoteam");
    AddCommandListener(Listener_TeamCommands, "spectate");

    HookEvent("player_team", Event_PlayerTeamPre, EventHookMode_Pre);
    HookEvent("player_team", Event_PlayerTeamPost, EventHookMode_Post);
    HookEvent("round_end", Event_RoundEnd, EventHookMode_PostNoCopy);
    HookEvent("announce_phase_end", Event_PhaseEnd, EventHookMode_PostNoCopy);
    HookEvent("cs_win_panel_match", Event_MatchEnd, EventHookMode_PostNoCopy);
    HookEvent("player_death", Event_PlayerDeath, EventHookMode_Post);
    HookEvent("player_hurt", Event_PlayerHurt, EventHookMode_Post);
    HookEvent("round_mvp", Event_RoundMvp, EventHookMode_Post);

    AutoExecConfig(true, "fusion_competitive");
    ConnectToDatabase();
}

public void OnConfigsExecuted()
{
    if (g_cvDbEnabled.BoolValue && g_hDb == null && !g_bDbConnecting)
    {
        ConnectToDatabase();
    }
}

public void OnMapStart()
{
    g_bFetchingManifest = false;

    if (g_cvDbEnabled.BoolValue && g_hDb == null && !g_bDbConnecting)
    {
        ConnectToDatabase();
    }

    if (g_hHeartbeatTimer != null)
    {
        delete g_hHeartbeatTimer;
    }
    if (g_hTeamEnforceTimer != null)
    {
        delete g_hTeamEnforceTimer;
    }

    float interval = g_cvHeartbeatInterval.FloatValue;
    g_hHeartbeatTimer = CreateTimer(interval, Timer_SendHeartbeat, _, TIMER_REPEAT | TIMER_FLAG_NO_MAPCHANGE);
    g_hTeamEnforceTimer = CreateTimer(1.0, Timer_EnforceTeams, _, TIMER_REPEAT | TIMER_FLAG_NO_MAPCHANGE);

    // Se o changelevel via RCON terminou antes do manifesto HTTP retornar, busca novamente agora
    if (!g_bMatchActive)
    {
        char cvCode[64];
        g_cvMatchCode.GetString(cvCode, sizeof(cvCode));
        TrimString(cvCode);
        if (cvCode[0] != '\0')
        {
            g_iManifestRetries = 0;
            SetTeamMenuDisabled(true);
            FetchMatchManifest(cvCode);
            return;
        }
    }

    // Aplica a configuracao da partida assim que o mapa escolhido no veto abre
    if (g_bMatchActive && g_sCurrentMatchCode[0] != '\0')
    {
        SetTeamMenuDisabled(true);

        if (g_sServerPassword[0] != '\0')
        {
            ServerCommand("sv_password \"%s\"", g_sServerPassword);
        }

        RefreshConnectedClientsCache();
        EnforceWhitelistAllClients();
        ApplyWarmupConfig();
        AssignAllConnectedPlayersToSides(true);
        StartNoShowCountdown();
    }
}

public void OnMapEnd()
{
    g_hNoShowTimer = null;
    g_hHeartbeatTimer = null;
    g_hTeamEnforceTimer = null;
}

public void OnMatchCodeConVarChanged(ConVar convar, const char[] oldValue, const char[] newValue)
{
    char trimmed[64];
    SanitizeSqlText(newValue, trimmed, sizeof(trimmed));

    if (trimmed[0] != '\0' && !StrEqual(trimmed, g_sCurrentMatchCode, false))
    {
        g_iManifestRetries = 0;
        SetTeamMenuDisabled(true);
        FetchMatchManifest(trimmed);
    }
}

// ============================================================================
// SANITIZACAO ESTRITA (ZERO QUEBRAS DE LINHA OU CARACTERES DE CONTROLE)
// ============================================================================

void SanitizeSqlText(const char[] input, char[] output, int maxlen)
{
    if (maxlen <= 0)
    {
        return;
    }

    int outIdx = 0;
    bool lastWasSpace = true;

    for (int i = 0; input[i] != '\0' && outIdx < (maxlen - 1); i++)
    {
        int ch = input[i] & 0xFF;

        // Remove CR (\r), LF (\n), TAB (\t) e qualquer caractere de controle ASCII
        if (ch == '\r' || ch == '\n' || ch == '\t' || ch < 32 || ch == 127)
        {
            if (!lastWasSpace && outIdx > 0 && outIdx < (maxlen - 1))
            {
                output[outIdx++] = ' ';
                lastWasSpace = true;
            }
            continue;
        }

        if (ch == ' ')
        {
            if (!lastWasSpace && outIdx < (maxlen - 1))
            {
                output[outIdx++] = ' ';
                lastWasSpace = true;
            }
            continue;
        }

        output[outIdx++] = input[i];
        lastWasSpace = false;
    }

    if (outIdx > 0 && output[outIdx - 1] == ' ')
    {
        outIdx--;
    }

    output[outIdx] = '\0';
}

// ============================================================================
// SISTEMA PROFISSIONAL DE DATABASE MYSQL (ASSINCRONO + TRANSACOES)
// ============================================================================

bool IsDatabaseReady()
{
    return (g_cvDbEnabled != null && g_cvDbEnabled.BoolValue && g_hDb != null && g_bDbTablesReady);
}

void ConnectToDatabase()
{
    if (g_cvDbEnabled != null && !g_cvDbEnabled.BoolValue)
    {
        return;
    }

    if (g_bDbConnecting)
    {
        return;
    }

    if (g_hDb != null)
    {
        delete g_hDb;
        g_hDb = null;
    }

    g_bDbTablesReady = false;

    char cfgName[64];
    if (g_cvDbConfig != null)
    {
        g_cvDbConfig.GetString(cfgName, sizeof(cfgName));
    }
    SanitizeSqlText(cfgName, cfgName, sizeof(cfgName));

    if (cfgName[0] == '\0')
    {
        strcopy(cfgName, sizeof(cfgName), "fusion_competitive");
    }

    if (!SQL_CheckConfig(cfgName))
    {
        if (SQL_CheckConfig("default"))
        {
            LogMessage("[FUSION DB] Config '%s' nao encontrada em databases.cfg, usando 'default'.", cfgName);
            strcopy(cfgName, sizeof(cfgName), "default");
        }
        else
        {
            LogError("[FUSION DB] Configuracao '%s' nao encontrada em addons/sourcemod/configs/databases.cfg.", cfgName);
            return;
        }
    }

    g_bDbConnecting = true;
    Database.Connect(SQL_OnDatabaseConnected, cfgName);
}

public void SQL_OnDatabaseConnected(Database db, const char[] error, any data)
{
    g_bDbConnecting = false;

    if (db == null || error[0] != '\0')
    {
        LogError("[FUSION DB] Falha ao conectar ao MySQL: %s", error);
        if (db != null)
        {
            delete db;
        }
        return;
    }

    char driver[32];
    db.Driver.GetIdentifier(driver, sizeof(driver));
    if (!StrEqual(driver, "mysql", false))
    {
        LogError("[FUSION DB] Driver invalido '%s'. Este plugin requer MySQL/MariaDB.", driver);
        delete db;
        return;
    }

    if (g_hDb != null)
    {
        delete g_hDb;
    }

    g_hDb = db;
    g_hDb.SetCharset("utf8mb4");

    PrintToServer("[FUSION DB] Conectado ao MySQL com sucesso (charset utf8mb4). Verificando tabelas...");
    CreateDatabaseTables();
}

void CreateDatabaseTables()
{
    if (g_hDb == null)
    {
        return;
    }

    Transaction txn = new Transaction();

    // Tabela 1: Perfil e Ranking Consolidado dos Jogadores (leitura direta pelo site)
    txn.AddQuery("CREATE TABLE IF NOT EXISTS `fusion_comp_players` (`id` INT UNSIGNED NOT NULL AUTO_INCREMENT, `steamid64` VARCHAR(32) NOT NULL, `steamid_1` VARCHAR(32) NOT NULL, `steamid_0` VARCHAR(32) NOT NULL, `steamid3` VARCHAR(32) NOT NULL, `account_id` INT UNSIGNED NOT NULL DEFAULT 0, `name` VARCHAR(64) NOT NULL, `elo` INT NOT NULL DEFAULT 1000, `elo_peak` INT NOT NULL DEFAULT 1000, `elo_level` TINYINT UNSIGNED NOT NULL DEFAULT 4, `matches_played` INT UNSIGNED NOT NULL DEFAULT 0, `wins` INT UNSIGNED NOT NULL DEFAULT 0, `losses` INT UNSIGNED NOT NULL DEFAULT 0, `draws` INT UNSIGNED NOT NULL DEFAULT 0, `win_rate` DECIMAL(5,2) NOT NULL DEFAULT 0.00, `kills` INT UNSIGNED NOT NULL DEFAULT 0, `deaths` INT UNSIGNED NOT NULL DEFAULT 0, `assists` INT UNSIGNED NOT NULL DEFAULT 0, `kdr` DECIMAL(6,2) NOT NULL DEFAULT 0.00, `headshots` INT UNSIGNED NOT NULL DEFAULT 0, `hs_percent` DECIMAL(5,2) NOT NULL DEFAULT 0.00, `mvps` INT UNSIGNED NOT NULL DEFAULT 0, `damage` BIGINT UNSIGNED NOT NULL DEFAULT 0, `rounds_played` INT UNSIGNED NOT NULL DEFAULT 0, `adr` DECIMAL(6,2) NOT NULL DEFAULT 0.00, `avg_rating` DECIMAL(4,2) NOT NULL DEFAULT 1.00, `last_match_code` VARCHAR(64) NOT NULL DEFAULT '', `last_played_at` TIMESTAMP NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP, `created_at` TIMESTAMP NULL DEFAULT CURRENT_TIMESTAMP, PRIMARY KEY (`id`), UNIQUE KEY `uq_steamid64` (`steamid64`), KEY `idx_elo` (`elo`), KEY `idx_kdr` (`kdr`), KEY `idx_steamid1` (`steamid_1`), KEY `idx_steamid0` (`steamid_0`), KEY `idx_account_id` (`account_id`)) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;");

    // Tabela 2: Historico de Partidas Competitivas
    txn.AddQuery("CREATE TABLE IF NOT EXISTS `fusion_comp_matches` (`id` INT UNSIGNED NOT NULL AUTO_INCREMENT, `match_code` VARCHAR(64) NOT NULL, `map_code` VARCHAR(64) NOT NULL, `team_a_name` VARCHAR(64) NOT NULL, `team_b_name` VARCHAR(64) NOT NULL, `team_a_score` TINYINT UNSIGNED NOT NULL DEFAULT 0, `team_b_score` TINYINT UNSIGNED NOT NULL DEFAULT 0, `winner_team` VARCHAR(8) NOT NULL, `team_a_avg_elo` DECIMAL(7,2) NOT NULL DEFAULT 1000.00, `team_b_avg_elo` DECIMAL(7,2) NOT NULL DEFAULT 1000.00, `team_a_win_prob` DECIMAL(5,4) NOT NULL DEFAULT 0.5000, `status` VARCHAR(24) NOT NULL DEFAULT 'finished', `finished_at` TIMESTAMP NULL DEFAULT CURRENT_TIMESTAMP, PRIMARY KEY (`id`), UNIQUE KEY `uq_match_code` (`match_code`), KEY `idx_finished_at` (`finished_at`)) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;");

    // Tabela 3: Estatisticas Individuais por Partida (Scoreboard e variacao de Elo)
    txn.AddQuery("CREATE TABLE IF NOT EXISTS `fusion_comp_match_players` (`id` INT UNSIGNED NOT NULL AUTO_INCREMENT, `match_code` VARCHAR(64) NOT NULL, `steamid64` VARCHAR(32) NOT NULL, `steamid_1` VARCHAR(32) NOT NULL, `steamid_0` VARCHAR(32) NOT NULL, `name` VARCHAR(64) NOT NULL, `team` VARCHAR(4) NOT NULL, `result` VARCHAR(8) NOT NULL, `kills` INT UNSIGNED NOT NULL DEFAULT 0, `deaths` INT UNSIGNED NOT NULL DEFAULT 0, `assists` INT UNSIGNED NOT NULL DEFAULT 0, `kdr` DECIMAL(6,2) NOT NULL DEFAULT 0.00, `headshots` INT UNSIGNED NOT NULL DEFAULT 0, `hs_percent` DECIMAL(5,2) NOT NULL DEFAULT 0.00, `mvps` INT UNSIGNED NOT NULL DEFAULT 0, `damage` INT UNSIGNED NOT NULL DEFAULT 0, `adr` DECIMAL(6,2) NOT NULL DEFAULT 0.00, `rating` DECIMAL(4,2) NOT NULL DEFAULT 1.00, `elo_before` INT NOT NULL DEFAULT 1000, `elo_delta` INT NOT NULL DEFAULT 0, `elo_after` INT NOT NULL DEFAULT 1000, `elo_level` TINYINT UNSIGNED NOT NULL DEFAULT 4, `created_at` TIMESTAMP NULL DEFAULT CURRENT_TIMESTAMP, PRIMARY KEY (`id`), UNIQUE KEY `uq_match_player` (`match_code`, `steamid64`), KEY `idx_player_history` (`steamid64`, `created_at`)) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;");

    g_hDb.Execute(txn, SQL_OnTablesCreated, SQL_OnTablesError);
}

public void SQL_OnTablesCreated(Database db, any data, int numQueries, DBResultSet[] results, any[] queryData)
{
    g_bDbTablesReady = true;
    PrintToServer("[FUSION DB] Tabelas MySQL (fusion_comp_players, fusion_comp_matches, fusion_comp_match_players) prontas.");

    if (g_bMatchActive && g_iRosterCount > 0)
    {
        SyncRosterEloFromDatabase();
    }
}

public void SQL_OnTablesError(Database db, any data, int numQueries, const char[] error, int failIndex, any[] queryData)
{
    g_bDbTablesReady = false;
    LogError("[FUSION DB] Erro ao criar/verificar tabelas MySQL (query #%d): %s", failIndex, error);
}

void SyncRosterEloFromDatabase()
{
    if (!IsDatabaseReady() || g_iRosterCount <= 0)
    {
        return;
    }

    for (int i = 0; i < g_iRosterCount; i++)
    {
        if (g_bRosterApiHasElo[i] || g_sRosterSteamId64[i][0] == '\0')
        {
            continue;
        }

        char query[256];
        g_hDb.Format(query, sizeof(query), "SELECT `elo`, `matches_played` FROM `fusion_comp_players` WHERE `steamid64` = '%s' LIMIT 1;", g_sRosterSteamId64[i]);
        g_hDb.Query(SQL_OnRosterEloLoaded, query, i);
    }
}

public void SQL_OnRosterEloLoaded(Database db, DBResultSet results, const char[] error, any rosterIdx)
{
    if (error[0] != '\0')
    {
        LogError("[FUSION DB] Erro ao consultar Elo previo do roster #%d: %s", rosterIdx, error);
        return;
    }

    if (results == null || !results.FetchRow())
    {
        return;
    }

    int idx = view_as<int>(rosterIdx);
    if (!g_bMatchActive || idx < 0 || idx >= g_iRosterCount || g_bEloCalculated)
    {
        return;
    }

    int dbElo = results.FetchInt(0);
    int dbMatches = results.FetchInt(1);

    if (dbElo > 0)
    {
        if (dbElo < g_cvEloMin.IntValue)
        {
            dbElo = g_cvEloMin.IntValue;
        }
        g_iRosterElo[idx] = dbElo;
        g_iRosterEloAfter[idx] = dbElo;
    }

    if (dbMatches > g_iRosterMatchesPlayed[idx])
    {
        g_iRosterMatchesPlayed[idx] = dbMatches;
    }

    RecalculateTeamEloMetrics();
}

void SaveMatchResultsToDatabase(int scoreA, int scoreB, const char[] winnerTeam)
{
    if (!g_cvDbEnabled.BoolValue || g_bDbMatchSaved)
    {
        return;
    }

    if (!IsDatabaseReady())
    {
        LogError("[FUSION DB] Banco MySQL indisponivel no encerramento da partida %s. Tentando reconectar...", g_sCurrentMatchCode);
        ConnectToDatabase();
        return;
    }

    if (g_iRosterCount <= 0 || g_sCurrentMatchCode[0] == '\0')
    {
        return;
    }

    g_bDbMatchSaved = true;

    int totalRounds = scoreA + scoreB;
    if (totalRounds < 1)
    {
        totalRounds = 1;
    }

    char cleanMatchCode[64], cleanMap[64], cleanTeamA[64], cleanTeamB[64], cleanWinner[16];
    SanitizeSqlText(g_sCurrentMatchCode, cleanMatchCode, sizeof(cleanMatchCode));
    SanitizeSqlText(g_sTargetMap, cleanMap, sizeof(cleanMap));
    SanitizeSqlText(g_sTeamAName, cleanTeamA, sizeof(cleanTeamA));
    SanitizeSqlText(g_sTeamBName, cleanTeamB, sizeof(cleanTeamB));
    SanitizeSqlText(winnerTeam, cleanWinner, sizeof(cleanWinner));

    if (cleanMap[0] == '\0')
    {
        char curMap[64];
        GetCurrentMap(curMap, sizeof(curMap));
        SanitizeSqlText(curMap, cleanMap, sizeof(cleanMap));
    }

    Transaction txn = new Transaction();

    // 1. Grava o registro consolidado da partida
    char matchQuery[1024];
    g_hDb.Format(
        matchQuery,
        sizeof(matchQuery),
        "INSERT INTO `fusion_comp_matches` (`match_code`, `map_code`, `team_a_name`, `team_b_name`, `team_a_score`, `team_b_score`, `winner_team`, `team_a_avg_elo`, `team_b_avg_elo`, `team_a_win_prob`, `status`) VALUES ('%s', '%s', '%s', '%s', %d, %d, '%s', %.2f, %.2f, %.4f, 'finished') ON DUPLICATE KEY UPDATE `map_code` = VALUES(`map_code`), `team_a_name` = VALUES(`team_a_name`), `team_b_name` = VALUES(`team_b_name`), `team_a_score` = VALUES(`team_a_score`), `team_b_score` = VALUES(`team_b_score`), `winner_team` = VALUES(`winner_team`), `team_a_avg_elo` = VALUES(`team_a_avg_elo`), `team_b_avg_elo` = VALUES(`team_b_avg_elo`), `team_a_win_prob` = VALUES(`team_a_win_prob`), `status` = 'finished';",
        cleanMatchCode,
        cleanMap,
        cleanTeamA,
        cleanTeamB,
        scoreA,
        scoreB,
        cleanWinner,
        g_fTeamAAvgElo,
        g_fTeamBAvgElo,
        g_fTeamAWinProb
    );
    txn.AddQuery(matchQuery);

    // 2. Grava as estatisticas individuais da partida e atualiza o perfil acumulado de cada jogador
    for (int i = 0; i < g_iRosterCount; i++)
    {
        if (g_sRosterSteamId64[i][0] == '\0')
        {
            continue;
        }

        char cleanName[64], cleanTeam[8], cleanResult[8];
        SanitizeSqlText(g_sRosterName[i], cleanName, sizeof(cleanName));
        if (cleanName[0] == '\0')
        {
            Format(cleanName, sizeof(cleanName), "Player_%d", g_iRosterAccountId[i]);
        }

        SanitizeSqlText(g_sRosterTeam[i], cleanTeam, sizeof(cleanTeam));

        int isWin = 0;
        int isLoss = 0;
        int isDraw = 0;

        if (StrEqual(cleanWinner, "draw", false))
        {
            isDraw = 1;
            strcopy(cleanResult, sizeof(cleanResult), "draw");
        }
        else if (StrEqual(cleanWinner, cleanTeam, false))
        {
            isWin = 1;
            strcopy(cleanResult, sizeof(cleanResult), "win");
        }
        else
        {
            isLoss = 1;
            strcopy(cleanResult, sizeof(cleanResult), "loss");
        }

        int kills = g_iStatKills[i];
        int deaths = g_iStatDeaths[i];
        int assists = g_iStatAssists[i];
        int headshots = g_iStatHeadshots[i];
        int mvps = g_iStatMvps[i];
        int damage = g_iStatDamage[i];

        float matchKdr = (deaths > 0) ? (float(kills) / float(deaths)) : float(kills);
        float matchHsPct = (kills > 0) ? ((float(headshots) * 100.0) / float(kills)) : 0.0;
        float matchAdr = float(damage) / float(totalRounds);
        float matchRating = g_fRosterPerfRating[i];

        int eloBefore = g_iRosterElo[i];
        int eloDelta = g_iRosterEloDelta[i];
        int eloAfter = g_iRosterEloAfter[i];
        int eloLevel = GetEloLevel(eloAfter);
        float initialWinRate = (isWin == 1) ? 100.0 : 0.0;

        // 2A. Registro da partida no historico do jogador
        char mpQuery[1280];
        g_hDb.Format(
            mpQuery,
            sizeof(mpQuery),
            "INSERT INTO `fusion_comp_match_players` (`match_code`, `steamid64`, `steamid_1`, `steamid_0`, `name`, `team`, `result`, `kills`, `deaths`, `assists`, `kdr`, `headshots`, `hs_percent`, `mvps`, `damage`, `adr`, `rating`, `elo_before`, `elo_delta`, `elo_after`, `elo_level`) VALUES ('%s', '%s', '%s', '%s', '%s', '%s', '%s', %d, %d, %d, %.2f, %d, %.2f, %d, %d, %.2f, %.2f, %d, %d, %d, %d) ON DUPLICATE KEY UPDATE `name` = VALUES(`name`), `team` = VALUES(`team`), `result` = VALUES(`result`), `kills` = VALUES(`kills`), `deaths` = VALUES(`deaths`), `assists` = VALUES(`assists`), `kdr` = VALUES(`kdr`), `headshots` = VALUES(`headshots`), `hs_percent` = VALUES(`hs_percent`), `mvps` = VALUES(`mvps`), `damage` = VALUES(`damage`), `adr` = VALUES(`adr`), `rating` = VALUES(`rating`), `elo_before` = VALUES(`elo_before`), `elo_delta` = VALUES(`elo_delta`), `elo_after` = VALUES(`elo_after`), `elo_level` = VALUES(`elo_level`);",
            cleanMatchCode,
            g_sRosterSteamId64[i],
            g_sRosterSteam2_1[i],
            g_sRosterSteam2_0[i],
            cleanName,
            cleanTeam,
            cleanResult,
            kills,
            deaths,
            assists,
            matchKdr,
            headshots,
            matchHsPct,
            mvps,
            damage,
            matchAdr,
            matchRating,
            eloBefore,
            eloDelta,
            eloAfter,
            eloLevel
        );
        txn.AddQuery(mpQuery);

        // 2B. Atualizacao atomica do ranking global e estatisticas acumuladas do jogador
        char playerQuery[1792];
        g_hDb.Format(
            playerQuery,
            sizeof(playerQuery),
            "INSERT INTO `fusion_comp_players` (`steamid64`, `steamid_1`, `steamid_0`, `steamid3`, `account_id`, `name`, `elo`, `elo_peak`, `elo_level`, `matches_played`, `wins`, `losses`, `draws`, `win_rate`, `kills`, `deaths`, `assists`, `kdr`, `headshots`, `hs_percent`, `mvps`, `damage`, `rounds_played`, `adr`, `avg_rating`, `last_match_code`) VALUES ('%s', '%s', '%s', '%s', %d, '%s', %d, %d, %d, 1, %d, %d, %d, %.2f, %d, %d, %d, %.2f, %d, %.2f, %d, %d, %d, %.2f, %.2f, '%s') ON DUPLICATE KEY UPDATE `steamid_1` = VALUES(`steamid_1`), `steamid_0` = VALUES(`steamid_0`), `steamid3` = VALUES(`steamid3`), `account_id` = VALUES(`account_id`), `name` = VALUES(`name`), `elo` = %d, `elo_peak` = GREATEST(`elo_peak`, %d), `elo_level` = %d, `win_rate` = ROUND(((`wins` + %d) * 100.0) / GREATEST(`matches_played` + 1, 1), 2), `kdr` = ROUND((`kills` + %d) / GREATEST(`deaths` + %d, 1), 2), `hs_percent` = ROUND(IF((`kills` + %d) > 0, ((`headshots` + %d) * 100.0) / (`kills` + %d), 0.00), 2), `adr` = ROUND((`damage` + %d) / GREATEST(`rounds_played` + %d, 1), 2), `avg_rating` = ROUND(((`avg_rating` * `matches_played`) + %.2f) / (`matches_played` + 1), 2), `matches_played` = `matches_played` + 1, `wins` = `wins` + %d, `losses` = `losses` + %d, `draws` = `draws` + %d, `kills` = `kills` + %d, `deaths` = `deaths` + %d, `assists` = `assists` + %d, `headshots` = `headshots` + %d, `mvps` = `mvps` + %d, `damage` = `damage` + %d, `rounds_played` = `rounds_played` + %d, `last_match_code` = '%s';",
            g_sRosterSteamId64[i],
            g_sRosterSteam2_1[i],
            g_sRosterSteam2_0[i],
            g_sRosterSteam3[i],
            g_iRosterAccountId[i],
            cleanName,
            eloAfter,
            eloAfter,
            eloLevel,
            isWin,
            isLoss,
            isDraw,
            initialWinRate,
            kills,
            deaths,
            assists,
            matchKdr,
            headshots,
            matchHsPct,
            mvps,
            damage,
            totalRounds,
            matchAdr,
            matchRating,
            cleanMatchCode,
            eloAfter,
            eloAfter,
            eloLevel,
            isWin,
            kills,
            deaths,
            kills,
            headshots,
            kills,
            damage,
            totalRounds,
            matchRating,
            isWin,
            isLoss,
            isDraw,
            kills,
            deaths,
            assists,
            headshots,
            mvps,
            damage,
            totalRounds,
            cleanMatchCode
        );
        txn.AddQuery(playerQuery);
    }

    DataPack pack = new DataPack();
    pack.WriteString(cleanMatchCode);

    g_hDb.Execute(txn, SQL_OnMatchSavedSuccess, SQL_OnMatchSavedError, pack);
}

public void SQL_OnMatchSavedSuccess(Database db, DataPack pack, int numQueries, DBResultSet[] results, any[] queryData)
{
    char savedCode[64];
    pack.Reset();
    pack.ReadString(savedCode, sizeof(savedCode));
    delete pack;

    PrintToServer("[FUSION DB] Partida %s e estatisticas/Elo dos jogadores gravados no MySQL (%d queries executadas).", savedCode, numQueries);
}

public void SQL_OnMatchSavedError(Database db, DataPack pack, int numQueries, const char[] error, int failIndex, any[] queryData)
{
    char failedCode[64];
    pack.Reset();
    pack.ReadString(failedCode, sizeof(failedCode));
    delete pack;

    g_bDbMatchSaved = false;
    LogError("[FUSION DB] Falha na transacao MySQL da partida %s (query #%d): %s", failedCode, failIndex, error);
}

void QueryPlayerDbStats(int client)
{
    if (!IsDatabaseReady())
    {
        PrintToChat(client, " \x04[FUSION]\x01 Nenhuma partida ativa neste servidor no momento.");
        return;
    }

    char auth64[32];
    if (!GetClientAuthId(client, AuthId_SteamID64, auth64, sizeof(auth64), false))
    {
        int accId = GetSteamAccountID(client);
        if (accId != 0)
        {
            AccountIdToSteamId64(accId, auth64, sizeof(auth64));
        }
    }

    if (auth64[0] == '\0')
    {
        PrintToChat(client, " \x04[FUSION]\x01 Nao foi possivel identificar sua SteamID.");
        return;
    }

    char query[256];
    g_hDb.Format(query, sizeof(query), "SELECT `elo`, `elo_level`, `kdr`, `kills`, `deaths`, `assists`, `win_rate`, `matches_played` FROM `fusion_comp_players` WHERE `steamid64` = '%s' LIMIT 1;", auth64);
    g_hDb.Query(SQL_OnPlayerStatsFetched, query, GetClientUserId(client));
}

public void SQL_OnPlayerStatsFetched(Database db, DBResultSet results, const char[] error, any userId)
{
    int client = GetClientOfUserId(userId);
    if (client <= 0 || !IsClientInGame(client))
    {
        return;
    }

    if (error[0] != '\0')
    {
        LogError("[FUSION DB] Erro ao consultar estatisticas do jogador: %s", error);
        return;
    }

    if (results == null || !results.FetchRow())
    {
        int defElo = g_cvEloDefault.IntValue;
        PrintToChat(client, " \x04[FUSION ELO]\x01 Voce ainda nao possui partidas registradas. Elo inicial: \x03%d\x01 (Nivel \x04%d\x01).", defElo, GetEloLevel(defElo));
        return;
    }

    int elo = results.FetchInt(0);
    int lvl = results.FetchInt(1);
    float kdr = results.FetchFloat(2);
    int kills = results.FetchInt(3);
    int deaths = results.FetchInt(4);
    int assists = results.FetchInt(5);
    float winRate = results.FetchFloat(6);
    int matches = results.FetchInt(7);

    PrintToChat(
        client,
        " \x04[FUSION ELO]\x01 Elo: \x03%d\x01 (Nivel \x04%d\x01) | KDR: \x04%.2f\x01 (%d/%d/%d) | Jogos: \x03%d\x01 (Win: \x04%.1f%%\x01)",
        elo,
        lvl,
        kdr,
        kills,
        deaths,
        assists,
        matches,
        winRate
    );
}

// ============================================================================
// COMANDOS ADMIN / RCON / JOGADORES
// ============================================================================

void SetTeamMenuDisabled(bool disabled)
{
    ConVar cvDisableTeamMenu = FindConVar("sv_disable_show_team_select_menu");
    if (cvDisableTeamMenu != null)
    {
        cvDisableTeamMenu.SetInt(disabled ? 1 : 0);
    }

    ConVar cvForceAssign = FindConVar("mp_force_assign_teams");
    if (cvForceAssign != null)
    {
        cvForceAssign.SetInt(0);
    }
}

public Action Cmd_DbStatus(int args)
{
    char cfgName[64];
    g_cvDbConfig.GetString(cfgName, sizeof(cfgName));

    PrintToServer("============= [FUSION MYSQL STATUS] =============");
    PrintToServer("Ativo (ConVar): %s | Config: %s", g_cvDbEnabled.BoolValue ? "SIM" : "NAO", cfgName);
    PrintToServer("Conectado: %s | Conectando: %s | Tabelas Prontas: %s",
        g_hDb != null ? "SIM" : "NAO",
        g_bDbConnecting ? "SIM" : "NAO",
        g_bDbTablesReady ? "SIM" : "NAO"
    );
    PrintToServer("Partida Atual Salva no MySQL: %s", g_bDbMatchSaved ? "SIM" : "NAO");
    PrintToServer("=================================================");
    return Plugin_Handled;
}

public Action Cmd_DbReconnect(int args)
{
    PrintToServer("[FUSION DB] Reiniciando conexao com o banco de dados MySQL...");
    ConnectToDatabase();
    return Plugin_Handled;
}

public Action Cmd_LoadMatch(int args)
{
    if (args < 1)
    {
        PrintToServer("[FUSION] Uso: sm_fusion_load_match <match_code>");
        return Plugin_Handled;
    }

    char code[64];
    GetCmdArg(1, code, sizeof(code));
    SanitizeSqlText(code, code, sizeof(code));

    if (code[0] != '\0')
    {
        g_iManifestRetries = 0;
        SetTeamMenuDisabled(true);
        FetchMatchManifest(code);
    }

    return Plugin_Handled;
}

public Action Cmd_ResetMatch(int args)
{
    LockServerPassword();
    KickAllNonAdmins("[FUSION] Servidor reiniciado para nova partida.");
    ResetMatchState();
    PrintToServer("[FUSION] Estado da partida competitiva resetado e senha bloqueada.");
    return Plugin_Handled;
}

public Action Cmd_SurrenderMatch(int args)
{
    char teamArg[8];
    if (args >= 1)
    {
        GetCmdArg(1, teamArg, sizeof(teamArg));
        TrimString(teamArg);
    }

    if (g_bMatchActive)
    {
        char surrenderedName[64];
        if (StrEqual(teamArg, "B", false))
        {
            strcopy(surrenderedName, sizeof(surrenderedName), g_sTeamBName);
        }
        else
        {
            strcopy(surrenderedName, sizeof(surrenderedName), g_sTeamAName);
        }
        PrintToChatAll(" \x02[FUSION]\x01 A equipe \x03%s\x01 aprovou a rendicao! Encerrando partida...", surrenderedName);
    }

    LockServerPassword();
    KickAllNonAdmins("[FUSION] Partida encerrada por rendicao.");
    ResetMatchState();
    PrintToServer("[FUSION] Partida encerrada por rendicao via RCON.");
    return Plugin_Handled;
}

public Action Cmd_KickAll(int args)
{
    char reason[192];
    GetCmdArgString(reason, sizeof(reason));
    StripQuotes(reason);

    if (reason[0] == '\0')
    {
        strcopy(reason, sizeof(reason), "[FUSION] Partida encerrada! Confira os resultados no portal.");
    }

    KickAllNonAdmins(reason);
    return Plugin_Handled;
}

public Action Cmd_ForceLive(int args)
{
    if (g_bMatchActive && !g_bMatchLive)
    {
        StartLiveMatch();
    }
    return Plugin_Handled;
}

public Action Cmd_EloPreview(int args)
{
    if (!g_bMatchActive || g_iRosterCount <= 0)
    {
        PrintToServer("[FUSION] Nenhuma partida ativa para simular Elo.");
        return Plugin_Handled;
    }

    int scoreA = GetTeamScore(g_iTeamASide);
    int scoreB = GetTeamScore(g_iTeamBSide);

    RecalculateTeamEloMetrics();
    PrintToServer("============= [FUSION ELO PREVIEW] =============");
    PrintToServer("Placar Atual: %s %d x %d %s", g_sTeamAName, scoreA, scoreB, g_sTeamBName);
    PrintToServer("Media Elo: %s = %.0f (Prob: %.1f%%) | %s = %.0f (Prob: %.1f%%)",
        g_sTeamAName, g_fTeamAAvgElo, g_fTeamAWinProb * 100.0,
        g_sTeamBName, g_fTeamBAvgElo, (1.0 - g_fTeamAWinProb) * 100.0
    );

    for (int i = 0; i < g_iRosterCount; i++)
    {
        int winDelta = PreviewPlayerEloDelta(i, true, scoreA, scoreB);
        int lossDelta = PreviewPlayerEloDelta(i, false, scoreA, scoreB);
        int lvl = GetEloLevel(g_iRosterElo[i]);
        PrintToServer("  [%s] %s | Elo: %d (Lvl %d) | Jogos: %d | Vitoria: %+d | Derrota: %+d",
            g_sRosterTeam[i],
            g_sRosterName[i],
            g_iRosterElo[i],
            lvl,
            g_iRosterMatchesPlayed[i],
            winDelta,
            lossDelta
        );
    }
    PrintToServer("================================================");
    return Plugin_Handled;
}

public Action Cmd_PlayerElo(int client, int args)
{
    if (client <= 0 || client > MaxClients || !IsClientInGame(client))
    {
        return Plugin_Handled;
    }

    if (!g_cvEloEnabled.BoolValue)
    {
        PrintToChat(client, " \x04[FUSION]\x01 O sistema de Elo esta desativado no momento.");
        return Plugin_Handled;
    }

    if (!g_bMatchActive)
    {
        QueryPlayerDbStats(client);
        return Plugin_Handled;
    }

    RecalculateTeamEloMetrics();

    int idx = FindRosterIndexByClient(client);
    if (idx != -1)
    {
        int scoreA = GetTeamScore(g_iTeamASide);
        int scoreB = GetTeamScore(g_iTeamBSide);
        int lvl = GetEloLevel(g_iRosterElo[idx]);
        int winGain = PreviewPlayerEloDelta(idx, true, scoreA, scoreB);
        int lossDrop = PreviewPlayerEloDelta(idx, false, scoreA, scoreB);
        float kdr = (g_iStatDeaths[idx] > 0) ? (float(g_iStatKills[idx]) / float(g_iStatDeaths[idx])) : float(g_iStatKills[idx]);

        PrintToChat(
            client,
            " \x04[FUSION ELO]\x01 Seu Elo: \x03%d\x01 (Nivel \x04%d\x01) | KDR: \x04%.2f\x01 (%d/%d/%d) | Projecao: \x04%+d\x01 / \x02%+d\x01",
            g_iRosterElo[idx],
            lvl,
            kdr,
            g_iStatKills[idx],
            g_iStatDeaths[idx],
            g_iStatAssists[idx],
            winGain,
            lossDrop
        );
    }

    PrintToChat(
        client,
        " \x04[FUSION ELO]\x01 Media: \x03%s\x01 (\x04%.0f\x01) vs \x03%s\x01 (\x04%.0f\x01) | Chance: \x04%.0f%%\x01 / \x04%.0f%%\x01",
        g_sTeamAName,
        g_fTeamAAvgElo,
        g_sTeamBName,
        g_fTeamBAvgElo,
        g_fTeamAWinProb * 100.0,
        (1.0 - g_fTeamAWinProb) * 100.0
    );

    return Plugin_Handled;
}

public Action Cmd_MatchStatus(int args)
{
    RecalculateTeamEloMetrics();

    PrintToServer("================ [FUSION STATUS v%s] ================", PLUGIN_VERSION);
    PrintToServer("Partida Ativa: %s | Ao Vivo: %s | Codigo: %s | Mapa Alvo: %s",
        g_bMatchActive ? "SIM" : "NAO",
        g_bMatchLive ? "SIM" : "NAO",
        g_sCurrentMatchCode[0] != '\0' ? g_sCurrentMatchCode : "(nenhum)",
        g_sTargetMap[0] != '\0' ? g_sTargetMap : "(nenhum)"
    );
    PrintToServer("MySQL Conectado: %s | Tabelas Prontas: %s | Salvo no DB: %s",
        g_hDb != null ? "SIM" : "NAO",
        g_bDbTablesReady ? "SIM" : "NAO",
        g_bDbMatchSaved ? "SIM" : "NAO"
    );
    PrintToServer("Time A (%s): %s [Elo Medio: %.0f] | Time B (%s): %s [Elo Medio: %.0f] | Lados Trocados: %s",
        g_sTeamAName,
        g_iTeamASide == CS_TEAM_CT ? "CT" : "TR",
        g_fTeamAAvgElo,
        g_sTeamBName,
        g_iTeamBSide == CS_TEAM_CT ? "CT" : "TR",
        g_fTeamBAvgElo,
        g_bSidesSwapped ? "SIM" : "NAO"
    );
    PrintToServer("--- Roster Carregado (%d jogadores) ---", g_iRosterCount);
    for (int i = 0; i < g_iRosterCount; i++)
    {
        int targetSide = GetRosterTargetSide(i);
        PrintToServer("  [%d] %s | Time %s -> Lado %s | Elo: %d (Lvl %d) | %s | Conectado=%s",
            i,
            g_sRosterName[i],
            g_sRosterTeam[i],
            targetSide == CS_TEAM_CT ? "CT" : "TR",
            g_iRosterElo[i],
            GetEloLevel(g_iRosterElo[i]),
            g_sRosterSteam2_1[i],
            g_bRosterConnected[i] ? "SIM" : "NAO"
        );
    }
    PrintToServer("--- Jogadores Conectados no Servidor ---");
    for (int c = 1; c <= MaxClients; c++)
    {
        if (IsClientConnected(c) && !IsFakeClient(c))
        {
            char name[64], auth[32];
            GetClientName(c, name, sizeof(name));
            GetClientAuthId(c, AuthId_Steam2, auth, sizeof(auth), false);
            int idx = FindRosterIndexByClient(c);
            int curTeam = IsClientInGame(c) ? GetClientTeam(c) : 0;
            int targetTeam = (idx != -1) ? GetRosterTargetSide(idx) : CS_TEAM_SPECTATOR;
            PrintToServer("  Client #%d (%s) | Auth=%s | RosterIdx=%d | TimeAtual=%d | TimeAlvo=%d",
                c, name, auth, idx, curTeam, targetTeam
            );
        }
    }
    PrintToServer("======================================================");
    return Plugin_Handled;
}

public Action Cmd_CalcSteamId(int args)
{
    if (args < 1)
    {
        PrintToServer("[FUSION] Uso: sm_fusion_steamid <STEAM_X:Y:Z | SteamID64 | [U:1:W]>");
        return Plugin_Handled;
    }

    char input[64];
    GetCmdArg(1, input, sizeof(input));
    TrimString(input);
    StripQuotes(input);

    int accountId = SteamIdToAccountId(input);
    if (accountId == 0)
    {
        PrintToServer("[FUSION] SteamID invalido: %s", input);
        return Plugin_Handled;
    }

    char s1_1[32], s0_1[32], s1_0[32], s0_0[32], s64[32], s3[32];
    CalculateAllSteamIdFormats(
        accountId,
        s1_1, sizeof(s1_1),
        s0_1, sizeof(s0_1),
        s1_0, sizeof(s1_0),
        s0_0, sizeof(s0_0),
        s64, sizeof(s64),
        s3, sizeof(s3)
    );

    int y = accountId & 1;
    PrintToServer("[FUSION] Conversao de SteamID (%s):", input);
    PrintToServer("  -> Formato ativo (Y=%d): %s | %s", y, (y == 1) ? s1_1 : s1_0, (y == 1) ? s0_1 : s0_0);
    PrintToServer("  -> STEAM_1:1 : %s", s1_1);
    PrintToServer("  -> STEAM_0:1 : %s", s0_1);
    PrintToServer("  -> STEAM_1:0 : %s", s1_0);
    PrintToServer("  -> STEAM_0:0 : %s", s0_0);
    PrintToServer("  -> SteamID64 : %s", s64);
    PrintToServer("  -> SteamID3  : %s", s3);

    return Plugin_Handled;
}

void LockServerPassword()
{
    ServerCommand("sv_password \"fsn_lock_%d_%d\"", GetTime(), GetURandomInt() & 0xFFFF);
}

void KickAllNonAdmins(const char[] reason)
{
    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientConnected(i) && !IsFakeClient(i))
        {
            KickClient(i, "%s", reason);
        }
    }
}

void ResetMatchState()
{
    g_bMatchActive = false;
    g_bMatchLive = false;
    g_bResultSubmitted = false;
    g_bDbMatchSaved = false;
    g_bSidesSwapped = false;
    g_bFetchingManifest = false;
    g_bEloCalculated = false;
    g_iManifestRetries = 0;
    g_iNoShowDeadline = 0;
    g_sPendingMatchCode[0] = '\0';
    g_sCurrentMatchCode[0] = '\0';
    g_sTargetMap[0] = '\0';
    g_sServerPassword[0] = '\0';
    g_iRosterCount = 0;
    g_iInitialTeamASide = CS_TEAM_CT;
    g_iInitialTeamBSide = CS_TEAM_T;
    g_iTeamASide = CS_TEAM_CT;
    g_iTeamBSide = CS_TEAM_T;

    int defaultElo = (g_cvEloDefault != null) ? g_cvEloDefault.IntValue : 1000;
    g_fTeamAAvgElo = float(defaultElo);
    g_fTeamBAvgElo = float(defaultElo);
    g_fTeamAWinProb = 0.5;

    SetTeamMenuDisabled(false);

    if (g_cvMatchCode != null)
    {
        g_cvMatchCode.SetString("");
    }

    if (g_hNoShowTimer != null)
    {
        delete g_hNoShowTimer;
        g_hNoShowTimer = null;
    }

    for (int c = 0; c <= MaxClients; c++)
    {
        g_iClientRosterIndex[c] = -1;
    }

    for (int i = 0; i < MAX_ROSTER; i++)
    {
        g_iRosterAccountId[i] = 0;
        g_iRosterCustomSide[i] = 0;
        g_sRosterRawId[i][0] = '\0';
        g_sRosterSteamId64[i][0] = '\0';
        g_sRosterSteam1_0[i][0] = '\0';
        g_sRosterSteam1_1[i][0] = '\0';
        g_sRosterSteam0_0[i][0] = '\0';
        g_sRosterSteam0_1[i][0] = '\0';
        g_sRosterSteam2_1[i][0] = '\0';
        g_sRosterSteam2_0[i][0] = '\0';
        g_sRosterSteam3[i][0] = '\0';
        g_sRosterName[i][0] = '\0';
        g_sRosterTeam[i][0] = '\0';
        g_bRosterConnected[i] = false;
        g_bRosterApiHasElo[i] = false;
        g_iStatKills[i] = 0;
        g_iStatDeaths[i] = 0;
        g_iStatAssists[i] = 0;
        g_iStatHeadshots[i] = 0;
        g_iStatMvps[i] = 0;
        g_iStatDamage[i] = 0;
        g_iRosterElo[i] = defaultElo;
        g_iRosterMatchesPlayed[i] = 0;
        g_iRosterEloDelta[i] = 0;
        g_iRosterEloAfter[i] = defaultElo;
        g_fRosterPerfRating[i] = 1.0;
    }
}

// ============================================================================
// SISTEMA PROFISSIONAL DE ELO, CALIBRACAO E PERFORMANCE INDIVIDUAL
// ============================================================================

int GetEloLevel(int elo)
{
    if (elo < 600)  return 1;
    if (elo < 800)  return 2;
    if (elo < 1000) return 3;
    if (elo < 1150) return 4;
    if (elo < 1300) return 5;
    if (elo < 1450) return 6;
    if (elo < 1600) return 7;
    if (elo < 1750) return 8;
    if (elo < 1950) return 9;
    return 10;
}

float ClampFloat(float val, float minVal, float maxVal)
{
    if (val < minVal) return minVal;
    if (val > maxVal) return maxVal;
    return val;
}

void RecalculateTeamEloMetrics()
{
    int defaultElo = g_cvEloDefault.IntValue;
    int sumA = 0, countA = 0;
    int sumB = 0, countB = 0;

    for (int i = 0; i < g_iRosterCount; i++)
    {
        int elo = (g_iRosterElo[i] > 0) ? g_iRosterElo[i] : defaultElo;
        if (StrEqual(g_sRosterTeam[i], "A", false))
        {
            sumA += elo;
            countA++;
        }
        else if (StrEqual(g_sRosterTeam[i], "B", false))
        {
            sumB += elo;
            countB++;
        }
    }

    g_fTeamAAvgElo = (countA > 0) ? (float(sumA) / float(countA)) : float(defaultElo);
    g_fTeamBAvgElo = (countB > 0) ? (float(sumB) / float(countB)) : float(defaultElo);

    float exponent = (g_fTeamBAvgElo - g_fTeamAAvgElo) / 400.0;
    exponent = ClampFloat(exponent, -10.0, 10.0);
    g_fTeamAWinProb = 1.0 / (1.0 + Pow(10.0, exponent));
}

float GetPlayerKFactor(int rosterIdx)
{
    int placementLimit = g_cvEloPlacementMatches.IntValue;
    if (g_iRosterMatchesPlayed[rosterIdx] < placementLimit)
    {
        return g_cvEloKPlacement.FloatValue;
    }
    return g_cvEloKBase.FloatValue;
}

float ComputeMarginOfVictoryMultiplier(int scoreA, int scoreB)
{
    int totalRounds = scoreA + scoreB;
    if (totalRounds <= 0)
    {
        return 1.0;
    }

    int diff = scoreA - scoreB;
    if (diff < 0)
    {
        diff = -diff;
    }

    float movWeight = g_cvEloMovWeight.FloatValue;
    float ratio = ClampFloat(float(diff) / float(totalRounds), 0.0, 1.0);
    return 1.0 + (movWeight * ratio);
}

float ComputePlayerPerformanceRating(int rosterIdx, int totalRounds)
{
    int safeRounds = (totalRounds > 0) ? totalRounds : 1;
    float fRounds = float(safeRounds);

    float kpr = float(g_iStatKills[rosterIdx]) / fRounds;
    float apr = float(g_iStatAssists[rosterIdx]) / fRounds;
    float adr = float(g_iStatDamage[rosterIdx]) / fRounds;

    int survivedRounds = safeRounds - g_iStatDeaths[rosterIdx];
    if (survivedRounds < 0)
    {
        survivedRounds = 0;
    }
    float survivalRate = float(survivedRounds) / fRounds;

    float killRating = kpr / 0.679;
    float survivalRating = survivalRate / 0.317;
    float damageRating = adr / 75.0;
    float assistRating = apr / 0.220;
    float mvpBonus = float(g_iStatMvps[rosterIdx]) * 0.03;

    float rating = (0.35 * killRating)
                 + (0.20 * survivalRating)
                 + (0.30 * damageRating)
                 + (0.15 * assistRating)
                 + mvpBonus;

    return ClampFloat(rating, 0.25, 2.50);
}

int PreviewPlayerEloDelta(int rosterIdx, bool isWinner, int scoreA, int scoreB)
{
    if (rosterIdx < 0 || rosterIdx >= g_iRosterCount)
    {
        return 0;
    }

    bool isTeamA = StrEqual(g_sRosterTeam[rosterIdx], "A", false);
    float expected = isTeamA ? g_fTeamAWinProb : (1.0 - g_fTeamAWinProb);
    float actual = isWinner ? 1.0 : 0.0;
    float kFactor = GetPlayerKFactor(rosterIdx);
    float mov = ComputeMarginOfVictoryMultiplier(scoreA, scoreB);

    int delta = RoundToNearest(kFactor * (actual - expected) * mov);

    if (isWinner && delta < 1)
    {
        delta = 1;
    }
    else if (!isWinner && delta > -1)
    {
        delta = -1;
    }

    int minElo = g_cvEloMin.IntValue;
    if (g_iRosterElo[rosterIdx] + delta < minElo)
    {
        delta = minElo - g_iRosterElo[rosterIdx];
    }

    return delta;
}

void CalculateMatchElo(int scoreA, int scoreB)
{
    if (g_bEloCalculated || g_iRosterCount <= 0)
    {
        return;
    }

    g_bEloCalculated = true;
    RecalculateTeamEloMetrics();

    int totalRounds = scoreA + scoreB;
    if (totalRounds < 1)
    {
        totalRounds = 1;
    }

    float actualA = 0.5;
    float actualB = 0.5;
    if (scoreA > scoreB)
    {
        actualA = 1.0;
        actualB = 0.0;
    }
    else if (scoreB > scoreA)
    {
        actualA = 0.0;
        actualB = 1.0;
    }

    float mov = ComputeMarginOfVictoryMultiplier(scoreA, scoreB);
    float perfWeight = g_cvEloPerfWeight.FloatValue;
    int minElo = g_cvEloMin.IntValue;

    // 1. Calcula rating individual de cada jogador e a media do respectivo time
    float sumRatingA = 0.0, sumRatingB = 0.0;
    int countA = 0, countB = 0;

    for (int i = 0; i < g_iRosterCount; i++)
    {
        g_fRosterPerfRating[i] = ComputePlayerPerformanceRating(i, totalRounds);
        if (StrEqual(g_sRosterTeam[i], "A", false))
        {
            sumRatingA += g_fRosterPerfRating[i];
            countA++;
        }
        else
        {
            sumRatingB += g_fRosterPerfRating[i];
            countB++;
        }
    }

    float avgRatingA = (countA > 0) ? (sumRatingA / float(countA)) : 1.0;
    float avgRatingB = (countB > 0) ? (sumRatingB / float(countB)) : 1.0;

    // 2. Aplica formula Elo combinando resultado coletivo, MoV e impacto individual
    for (int i = 0; i < g_iRosterCount; i++)
    {
        if (!g_cvEloEnabled.BoolValue)
        {
            g_iRosterEloDelta[i] = 0;
            g_iRosterEloAfter[i] = g_iRosterElo[i];
            continue;
        }

        bool isTeamA = StrEqual(g_sRosterTeam[i], "A", false);
        float expected = isTeamA ? g_fTeamAWinProb : (1.0 - g_fTeamAWinProb);
        float actual = isTeamA ? actualA : actualB;
        float teamAvgRating = isTeamA ? avgRatingA : avgRatingB;

        float kFactor = GetPlayerKFactor(i);
        float baseDelta = kFactor * (actual - expected) * mov;

        float perfDiff = ClampFloat(g_fRosterPerfRating[i] - teamAvgRating, -0.50, 0.50);
        float perfAdjustment = kFactor * perfDiff * perfWeight;

        int finalDelta = RoundToNearest(baseDelta + perfAdjustment);

        // Garante integridade competitiva: vitoria nunca tira Elo, derrota nunca da Elo
        if (actual > 0.5 && finalDelta < 1)
        {
            finalDelta = 1;
        }
        else if (actual < 0.5 && finalDelta > -1)
        {
            finalDelta = -1;
        }

        int newElo = g_iRosterElo[i] + finalDelta;
        if (newElo < minElo)
        {
            newElo = minElo;
            finalDelta = newElo - g_iRosterElo[i];
        }

        g_iRosterEloDelta[i] = finalDelta;
        g_iRosterEloAfter[i] = newElo;
    }
}

void AnnounceMatchEloSummary()
{
    if (!g_cvEloEnabled.BoolValue || !g_bEloCalculated)
    {
        return;
    }

    for (int c = 1; c <= MaxClients; c++)
    {
        if (!IsClientInGame(c) || IsFakeClient(c))
        {
            continue;
        }

        int idx = FindRosterIndexByClient(c);
        if (idx == -1)
        {
            continue;
        }

        int oldLvl = GetEloLevel(g_iRosterElo[idx]);
        int newLvl = GetEloLevel(g_iRosterEloAfter[idx]);

        PrintToChat(
            c,
            " \x04[FUSION ELO]\x01 Rating da partida: \x03%.2f\x01 | Elo: \x03%d\x01 -> \x04%d\x01 (%s%+d\x01) | Nivel \x04%d\x01",
            g_fRosterPerfRating[idx],
            g_iRosterElo[idx],
            g_iRosterEloAfter[idx],
            g_iRosterEloDelta[idx] >= 0 ? "\x04" : "\x02",
            g_iRosterEloDelta[idx],
            newLvl
        );

        if (newLvl > oldLvl)
        {
            PrintToChat(c, " \x04[FUSION ELO]\x01 PARABENS! Voce subiu para o \x04Nivel %d\x01!", newLvl);
        }
        else if (newLvl < oldLvl)
        {
            PrintToChat(c, " \x02[FUSION ELO]\x01 Voce caiu para o \x02Nivel %d\x01.", newLvl);
        }
    }
}

// ============================================================================
// SISTEMA DE CALCULO E CONVERSAO DE STEAMID (64-BIT SEGURO EM SOURCEPAWN)
// ============================================================================

int SteamIdToAccountId(const char[] rawInput)
{
    char input[64];
    strcopy(input, sizeof(input), rawInput);
    TrimString(input);
    StripQuotes(input);

    if (input[0] == '\0')
    {
        return 0;
    }

    if (StrContains(input, "STEAM_", false) == 0)
    {
        char parts[3][24];
        if (ExplodeString(input[6], ":", parts, sizeof(parts), sizeof(parts[])) != 3)
        {
            return 0;
        }

        int y = StringToInt(parts[1]);
        int z = StringToInt(parts[2]);
        if ((y != 0 && y != 1) || z < 0)
        {
            return 0;
        }

        return (z << 1) | y;
    }

    if (StrContains(input, "[U:1:", false) == 0 || StrContains(input, "U:1:", false) == 0)
    {
        int start = (input[0] == '[') ? 5 : 4;
        char numStr[24];
        strcopy(numStr, sizeof(numStr), input[start]);
        ReplaceString(numStr, sizeof(numStr), "]", "");
        return ParseUnsignedUint32(numStr);
    }

    int len = strlen(input);
    if (len == 17 && StrContains(input, "7656119") == 0)
    {
        return SteamId64ToAccountId(input);
    }

    if (len > 0 && len <= 10 && IsNumericString(input))
    {
        return ParseUnsignedUint32(input);
    }

    return 0;
}

int SteamId64ToAccountId(const char[] steamId64)
{
    static const char baseOffset[] = "76561197960265728";

    if (strlen(steamId64) != 17 || !IsNumericString(steamId64))
    {
        return 0;
    }

    if (strcmp(steamId64, baseOffset) <= 0)
    {
        return 0;
    }

    char diff[20];
    diff[17] = '\0';

    int borrow = 0;
    for (int i = 16; i >= 0; i--)
    {
        int dTop = (steamId64[i] - '0') - borrow;
        int dBot = (baseOffset[i] - '0');

        if (dTop < dBot)
        {
            dTop += 10;
            borrow = 1;
        }
        else
        {
            borrow = 0;
        }

        diff[i] = '0' + (dTop - dBot);
    }

    return ParseUnsignedUint32(diff);
}

void AccountIdToSteamId64(int accountId, char[] buffer, int maxlen)
{
    static const char baseOffset[] = "76561197960265728";

    char result[20];
    strcopy(result, sizeof(result), baseOffset);

    int remVal = accountId;
    int carry = 0;

    for (int i = 16; i >= 0; i--)
    {
        int digitToAdd = 0;
        if (remVal != 0)
        {
            if (remVal < 0)
            {
                int low = remVal & 0x7FFFFFFF;
                digitToAdd = (low % 10) + 8;
                remVal = (low / 10) + 214748364;
                if (digitToAdd >= 10)
                {
                    digitToAdd -= 10;
                    remVal += 1;
                }
            }
            else
            {
                digitToAdd = remVal % 10;
                remVal /= 10;
            }
        }

        int sum = (result[i] - '0') + digitToAdd + carry;
        result[i] = '0' + (sum % 10);
        carry = sum / 10;
    }

    strcopy(buffer, maxlen, result);
}

void AccountIdToSteamId2(int accountId, int universe, char[] buffer, int maxlen)
{
    int y = accountId & 1;
    int z = (accountId >>> 1);
    Format(buffer, maxlen, "STEAM_%d:%d:%d", universe, y, z);
}

void CalculateAllSteamIdFormats(
    int accountId,
    char[] steam1_1, int len1_1,
    char[] steam0_1, int len0_1,
    char[] steam1_0, int len1_0,
    char[] steam0_0, int len0_0,
    char[] steam64, int len64,
    char[] steam3, int len3
)
{
    int z = (accountId >>> 1);

    Format(steam1_1, len1_1, "STEAM_1:1:%d", z);
    Format(steam0_1, len0_1, "STEAM_0:1:%d", z);
    Format(steam1_0, len1_0, "STEAM_1:0:%d", z);
    Format(steam0_0, len0_0, "STEAM_0:0:%d", z);

    AccountIdToSteamId64(accountId, steam64, len64);
    Format(steam3, len3, "[U:1:%d]", accountId);
}

int ParseUnsignedUint32(const char[] str)
{
    int acc = 0;
    for (int i = 0; str[i] != '\0'; i++)
    {
        if (str[i] < '0' || str[i] > '9')
        {
            break;
        }
        acc = (acc * 10) + (str[i] - '0');
    }
    return acc;
}

bool IsNumericString(const char[] str)
{
    if (str[0] == '\0')
    {
        return false;
    }

    for (int i = 0; str[i] != '\0'; i++)
    {
        if (str[i] < '0' || str[i] > '9')
        {
            return false;
        }
    }
    return true;
}

// ============================================================================
// HTTP CLIENT, HELPERS JSON SEGUROS & MANIFESTO DA PARTIDA
// ============================================================================

int ParseSideString(const char[] sideStr)
{
    if (StrEqual(sideStr, "TR", false) || StrEqual(sideStr, "T", false) || StrEqual(sideStr, "TERRORIST", false) || StrEqual(sideStr, "2", false))
    {
        return CS_TEAM_T;
    }
    if (StrEqual(sideStr, "CT", false) || StrEqual(sideStr, "COUNTER-TERRORIST", false) || StrEqual(sideStr, "3", false))
    {
        return CS_TEAM_CT;
    }
    return 0;
}

void NormalizeRosterTeam(const char[] rawTeam, char[] outTeam, int maxlen)
{
    if (StrEqual(rawTeam, "A", false) || StrEqual(rawTeam, "1", false) || StrEqual(rawTeam, "team_a", false) || StrEqual(rawTeam, "team1", false))
    {
        strcopy(outTeam, maxlen, "A");
    }
    else if (StrEqual(rawTeam, "B", false) || StrEqual(rawTeam, "2", false) || StrEqual(rawTeam, "team_b", false) || StrEqual(rawTeam, "team2", false))
    {
        strcopy(outTeam, maxlen, "B");
    }
    else
    {
        strcopy(outTeam, maxlen, rawTeam);
    }
}

void JsonGetStringSafe(JSONObject obj, const char[] key, char[] buffer, int maxlen)
{
    buffer[0] = '\0';
    if (obj == null || !obj.HasKey(key) || obj.IsNull(key))
    {
        return;
    }
    obj.GetString(key, buffer, maxlen);
}

int JsonGetIntSafe(JSONObject obj, const char[] key, int defaultValue = 0)
{
    if (obj == null || !obj.HasKey(key) || obj.IsNull(key))
    {
        return defaultValue;
    }
    return obj.GetInt(key);
}

HTTPRequest BuildApiRequest(const char[] endpoint, bool isPost = false)
{
    char baseUrl[256], token[128], fullUrl[384];
    g_cvApiUrl.GetString(baseUrl, sizeof(baseUrl));
    g_cvServerToken.GetString(token, sizeof(token));

    TrimString(baseUrl);
    TrimString(token);

    if (baseUrl[0] == '\0')
    {
        return null;
    }

    int len = strlen(baseUrl);
    if (len > 0 && baseUrl[len - 1] == '/')
    {
        baseUrl[len - 1] = '\0';
    }

    Format(fullUrl, sizeof(fullUrl), "%s%s", baseUrl, endpoint);

    HTTPRequest req = new HTTPRequest(fullUrl);
    if (req == null)
    {
        return null;
    }

    req.SetHeader("Accept", "application/json");
    req.SetHeader("User-Agent", "Mozilla/5.0 (compatible; FusionCSGOServer/1.7)");
    req.SetHeader("X-Fusion-Server-Token", token);

    if (isPost)
    {
        req.SetHeader("Content-Type", "application/json");
    }

    return req;
}

void FetchMatchManifest(const char[] matchCode)
{
    if (g_bFetchingManifest && StrEqual(matchCode, g_sPendingMatchCode, false))
    {
        return;
    }

    char endpoint[128];
    Format(endpoint, sizeof(endpoint), "/matches/%s", matchCode);

    HTTPRequest req = BuildApiRequest(endpoint, false);
    if (req == null)
    {
        LogError("[FUSION] Nao foi possivel criar requisicao HTTP para carregar a partida %s.", matchCode);
        return;
    }

    g_bFetchingManifest = true;
    strcopy(g_sPendingMatchCode, sizeof(g_sPendingMatchCode), matchCode);
    req.Get(OnManifestReceived);
}

public Action Timer_RetryManifest(Handle timer)
{
    if (!g_bMatchActive && g_sPendingMatchCode[0] != '\0' && g_iManifestRetries < 5)
    {
        g_iManifestRetries++;
        PrintToServer("[FUSION] Tentando recarregar manifesto da partida %s (tentativa %d/5)...", g_sPendingMatchCode, g_iManifestRetries);
        FetchMatchManifest(g_sPendingMatchCode);
    }
    return Plugin_Stop;
}

void ParseRosterArray(JSONArray roster, const char[] forcedTeam)
{
    if (roster == null)
    {
        return;
    }

    int defaultElo = g_cvEloDefault.IntValue;
    int len = roster.Length;

    for (int i = 0; i < len && g_iRosterCount < MAX_ROSTER; i++)
    {
        if (roster.IsNull(i))
        {
            continue;
        }

        JSONObject playerObj = view_as<JSONObject>(roster.Get(i));
        if (playerObj == null)
        {
            continue;
        }

        char s10[32], s11[32], s00[32], s01[32], rawSteamId[32];
        JsonGetStringSafe(playerObj, "steam_1_0", s10, sizeof(s10));
        JsonGetStringSafe(playerObj, "steam_1_1", s11, sizeof(s11));
        JsonGetStringSafe(playerObj, "steam_0_0", s00, sizeof(s00));
        JsonGetStringSafe(playerObj, "steam_0_1", s01, sizeof(s01));

        JsonGetStringSafe(playerObj, "steamid64", rawSteamId, sizeof(rawSteamId));
        if (rawSteamId[0] == '\0')
        {
            JsonGetStringSafe(playerObj, "steam_id_64", rawSteamId, sizeof(rawSteamId));
        }
        if (rawSteamId[0] == '\0')
        {
            JsonGetStringSafe(playerObj, "steam_id", rawSteamId, sizeof(rawSteamId));
        }
        if (rawSteamId[0] == '\0')
        {
            JsonGetStringSafe(playerObj, "steamid", rawSteamId, sizeof(rawSteamId));
        }

        int accountId = SteamIdToAccountId(rawSteamId);
        if (accountId == 0 && s10[0] != '\0') accountId = SteamIdToAccountId(s10);
        if (accountId == 0 && s11[0] != '\0') accountId = SteamIdToAccountId(s11);
        if (accountId == 0 && s00[0] != '\0') accountId = SteamIdToAccountId(s00);
        if (accountId == 0 && s01[0] != '\0') accountId = SteamIdToAccountId(s01);

        if (accountId != 0 || s10[0] != '\0' || s11[0] != '\0' || s00[0] != '\0' || s01[0] != '\0')
        {
            int slot = g_iRosterCount;
            g_iRosterAccountId[slot] = accountId;
            strcopy(g_sRosterRawId[slot], sizeof(g_sRosterRawId[]), rawSteamId[0] != '\0' ? rawSteamId : s10);

            int z = (accountId >>> 1);

            if (s10[0] != '\0') strcopy(g_sRosterSteam1_0[slot], sizeof(g_sRosterSteam1_0[]), s10);
            else if (accountId != 0) Format(g_sRosterSteam1_0[slot], sizeof(g_sRosterSteam1_0[]), "STEAM_1:0:%d", z);

            if (s11[0] != '\0') strcopy(g_sRosterSteam1_1[slot], sizeof(g_sRosterSteam1_1[]), s11);
            else if (accountId != 0) Format(g_sRosterSteam1_1[slot], sizeof(g_sRosterSteam1_1[]), "STEAM_1:1:%d", z);

            if (s00[0] != '\0') strcopy(g_sRosterSteam0_0[slot], sizeof(g_sRosterSteam0_0[]), s00);
            else if (accountId != 0) Format(g_sRosterSteam0_0[slot], sizeof(g_sRosterSteam0_0[]), "STEAM_0:0:%d", z);

            if (s01[0] != '\0') strcopy(g_sRosterSteam0_1[slot], sizeof(g_sRosterSteam0_1[]), s01);
            else if (accountId != 0) Format(g_sRosterSteam0_1[slot], sizeof(g_sRosterSteam0_1[]), "STEAM_0:1:%d", z);

            if (accountId != 0)
            {
                AccountIdToSteamId64(accountId, g_sRosterSteamId64[slot], sizeof(g_sRosterSteamId64[]));
                AccountIdToSteamId2(accountId, 1, g_sRosterSteam2_1[slot], sizeof(g_sRosterSteam2_1[]));
                AccountIdToSteamId2(accountId, 0, g_sRosterSteam2_0[slot], sizeof(g_sRosterSteam2_0[]));
                Format(g_sRosterSteam3[slot], sizeof(g_sRosterSteam3[]), "[U:1:%d]", accountId);
            }

            char rawName[64];
            JsonGetStringSafe(playerObj, "name", rawName, sizeof(rawName));
            if (rawName[0] == '\0')
            {
                JsonGetStringSafe(playerObj, "nickname", rawName, sizeof(rawName));
            }
            SanitizeSqlText(rawName, g_sRosterName[slot], sizeof(g_sRosterName[]));

            if (forcedTeam[0] != '\0')
            {
                strcopy(g_sRosterTeam[slot], sizeof(g_sRosterTeam[]), forcedTeam);
            }
            else
            {
                char rawTeam[16];
                JsonGetStringSafe(playerObj, "team", rawTeam, sizeof(rawTeam));
                if (rawTeam[0] == '\0')
                {
                    JsonGetStringSafe(playerObj, "team_slot", rawTeam, sizeof(rawTeam));
                }
                NormalizeRosterTeam(rawTeam, g_sRosterTeam[slot], sizeof(g_sRosterTeam[]));
            }

            char playerSide[24];
            JsonGetStringSafe(playerObj, "side", playerSide, sizeof(playerSide));
            if (playerSide[0] == '\0')
            {
                JsonGetStringSafe(playerObj, "starting_side", playerSide, sizeof(playerSide));
            }
            TrimString(playerSide);
            g_iRosterCustomSide[slot] = ParseSideString(playerSide);

            // Leitura do Elo e historico competitivo do jogador
            int playerElo = JsonGetIntSafe(playerObj, "elo", 0);
            if (playerElo <= 0)
            {
                playerElo = JsonGetIntSafe(playerObj, "rating", 0);
            }
            if (playerElo <= 0)
            {
                playerElo = JsonGetIntSafe(playerObj, "mmr", 0);
            }

            if (playerElo > 0)
            {
                g_bRosterApiHasElo[slot] = true;
            }
            else
            {
                g_bRosterApiHasElo[slot] = false;
                playerElo = defaultElo;
            }

            if (playerElo < g_cvEloMin.IntValue)
            {
                playerElo = g_cvEloMin.IntValue;
            }

            int matchesPlayed = JsonGetIntSafe(playerObj, "matches_played", -1);
            if (matchesPlayed < 0)
            {
                matchesPlayed = JsonGetIntSafe(playerObj, "competitive_matches", 0);
            }

            g_iRosterElo[slot] = playerElo;
            g_iRosterEloAfter[slot] = playerElo;
            g_iRosterEloDelta[slot] = 0;
            g_iRosterMatchesPlayed[slot] = matchesPlayed;
            g_fRosterPerfRating[slot] = 1.0;

            g_bRosterConnected[slot] = false;
            g_iRosterCount++;
        }
        else
        {
            LogError("[FUSION] Jogador ignorado no roster por SteamID invalido ou vazio: '%s'", rawSteamId);
        }

        delete playerObj;
    }
}

public void OnManifestReceived(HTTPResponse response, any value, const char[] error)
{
    g_bFetchingManifest = false;

    if (response.Status != HTTPStatus_OK || response.Data == null)
    {
        LogError("[FUSION] Falha ao obter manifesto da partida %s (HTTP %d): %s", g_sPendingMatchCode, response.Status, error);
        if (g_sPendingMatchCode[0] != '\0' && g_iManifestRetries < 5)
        {
            CreateTimer(3.0, Timer_RetryManifest, _, TIMER_FLAG_NO_MAPCHANGE);
        }
        return;
    }

    g_iManifestRetries = 0;

    JSONObject root = view_as<JSONObject>(response.Data);
    if (root == null)
    {
        LogError("[FUSION] Resposta de manifesto JSON nula.");
        return;
    }

    JSONObject matchObj = null;
    bool ownsMatchObj = false;

    if (root.HasKey("match") && !root.IsNull("match"))
    {
        matchObj = view_as<JSONObject>(root.Get("match"));
        ownsMatchObj = true;
    }
    else if (root.HasKey("data") && !root.IsNull("data"))
    {
        matchObj = view_as<JSONObject>(root.Get("data"));
        ownsMatchObj = true;
    }
    else
    {
        matchObj = root;
    }

    if (matchObj == null)
    {
        LogError("[FUSION] Falha ao ler objeto da partida no manifesto.");
        return;
    }

    ResetMatchState();

    JsonGetStringSafe(matchObj, "match_code", g_sCurrentMatchCode, sizeof(g_sCurrentMatchCode));
    if (g_sCurrentMatchCode[0] == '\0')
    {
        strcopy(g_sCurrentMatchCode, sizeof(g_sCurrentMatchCode), g_sPendingMatchCode);
    }

    JsonGetStringSafe(matchObj, "map_code", g_sTargetMap, sizeof(g_sTargetMap));
    JsonGetStringSafe(matchObj, "team_a_name", g_sTeamAName, sizeof(g_sTeamAName));
    JsonGetStringSafe(matchObj, "team_b_name", g_sTeamBName, sizeof(g_sTeamBName));

    SanitizeSqlText(g_sCurrentMatchCode, g_sCurrentMatchCode, sizeof(g_sCurrentMatchCode));
    SanitizeSqlText(g_sTargetMap, g_sTargetMap, sizeof(g_sTargetMap));
    ReplaceString(g_sTeamAName, sizeof(g_sTeamAName), "\"", "");
    ReplaceString(g_sTeamBName, sizeof(g_sTeamBName), "\"", "");
    SanitizeSqlText(g_sTeamAName, g_sTeamAName, sizeof(g_sTeamAName));
    SanitizeSqlText(g_sTeamBName, g_sTeamBName, sizeof(g_sTeamBName));

    if (g_cvMatchCode != null)
    {
        g_cvMatchCode.SetString(g_sCurrentMatchCode);
    }

    if (g_sTeamAName[0] == '\0')
    {
        strcopy(g_sTeamAName, sizeof(g_sTeamAName), "Time A");
    }
    if (g_sTeamBName[0] == '\0')
    {
        strcopy(g_sTeamBName, sizeof(g_sTeamBName), "Time B");
    }

    JsonGetStringSafe(matchObj, "server_password", g_sServerPassword, sizeof(g_sServerPassword));
    ReplaceString(g_sServerPassword, sizeof(g_sServerPassword), "\"", "");
    SanitizeSqlText(g_sServerPassword, g_sServerPassword, sizeof(g_sServerPassword));
    if (g_sServerPassword[0] != '\0')
    {
        ServerCommand("sv_password \"%s\"", g_sServerPassword);
    }

    char sideA[24], sideB[24];
    JsonGetStringSafe(matchObj, "team_a_side", sideA, sizeof(sideA));
    if (sideA[0] == '\0')
    {
        JsonGetStringSafe(matchObj, "side_a", sideA, sizeof(sideA));
    }
    if (sideA[0] == '\0')
    {
        JsonGetStringSafe(matchObj, "team1_side", sideA, sizeof(sideA));
    }

    JsonGetStringSafe(matchObj, "team_b_side", sideB, sizeof(sideB));
    if (sideB[0] == '\0')
    {
        JsonGetStringSafe(matchObj, "side_b", sideB, sizeof(sideB));
    }
    if (sideB[0] == '\0')
    {
        JsonGetStringSafe(matchObj, "team2_side", sideB, sizeof(sideB));
    }

    TrimString(sideA);
    TrimString(sideB);

    int parsedA = ParseSideString(sideA);
    int parsedB = ParseSideString(sideB);

    if (parsedA != 0 && parsedB != 0)
    {
        g_iInitialTeamASide = parsedA;
        g_iInitialTeamBSide = parsedB;
    }
    else if (parsedA != 0)
    {
        g_iInitialTeamASide = parsedA;
        g_iInitialTeamBSide = (parsedA == CS_TEAM_CT) ? CS_TEAM_T : CS_TEAM_CT;
    }
    else if (parsedB != 0)
    {
        g_iInitialTeamBSide = parsedB;
        g_iInitialTeamASide = (parsedB == CS_TEAM_CT) ? CS_TEAM_T : CS_TEAM_CT;
    }
    else
    {
        g_iInitialTeamASide = CS_TEAM_CT;
        g_iInitialTeamBSide = CS_TEAM_T;
    }

    g_iTeamASide = g_iInitialTeamASide;
    g_iTeamBSide = g_iInitialTeamBSide;

    g_iConnectTimeout = JsonGetIntSafe(matchObj, "connect_timeout_seconds", 180);
    if (g_iConnectTimeout < 60)
    {
        g_iConnectTimeout = 180;
    }
    g_iNoShowDeadline = GetTime() + g_iConnectTimeout;

    if (matchObj.HasKey("roster") && !matchObj.IsNull("roster"))
    {
        JSONArray roster = view_as<JSONArray>(matchObj.Get("roster"));
        ParseRosterArray(roster, "");
        if (roster != null) delete roster;
    }
    else if (matchObj.HasKey("players") && !matchObj.IsNull("players"))
    {
        JSONArray players = view_as<JSONArray>(matchObj.Get("players"));
        ParseRosterArray(players, "");
        if (players != null) delete players;
    }
    else
    {
        if (matchObj.HasKey("team_a_players") && !matchObj.IsNull("team_a_players"))
        {
            JSONArray teamA = view_as<JSONArray>(matchObj.Get("team_a_players"));
            ParseRosterArray(teamA, "A");
            if (teamA != null) delete teamA;
        }
        if (matchObj.HasKey("team_b_players") && !matchObj.IsNull("team_b_players"))
        {
            JSONArray teamB = view_as<JSONArray>(matchObj.Get("team_b_players"));
            ParseRosterArray(teamB, "B");
            if (teamB != null) delete teamB;
        }
    }

    if (ownsMatchObj)
    {
        delete matchObj;
    }

    RecalculateTeamEloMetrics();
    g_bMatchActive = true;
    SetTeamMenuDisabled(true);

    // Sincroniza Elo previo do MySQL caso a API nao tenha enviado rating individual
    SyncRosterEloFromDatabase();

    PrintToServer("[FUSION] Partida %s carregada (%d jogadores, mapa alvo=%s, Time A (%s)=%s [Elo %.0f], Time B (%s)=%s [Elo %.0f]).",
        g_sCurrentMatchCode,
        g_iRosterCount,
        g_sTargetMap,
        g_sTeamAName,
        g_iTeamASide == CS_TEAM_CT ? "CT" : "TR",
        g_fTeamAAvgElo,
        g_sTeamBName,
        g_iTeamBSide == CS_TEAM_CT ? "CT" : "TR",
        g_fTeamBAvgElo
    );

    RefreshConnectedClientsCache();
    EnforceWhitelistAllClients();
    ApplyWarmupConfig();
    AssignAllConnectedPlayersToSides(true);
    StartNoShowCountdown();
}

public Action Timer_SendHeartbeat(Handle timer)
{
    char token[128];
    g_cvServerToken.GetString(token, sizeof(token));
    if (token[0] == '\0')
    {
        return Plugin_Continue;
    }

    char currentMap[64];
    GetCurrentMap(currentMap, sizeof(currentMap));

    int players = 0;
    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientInGame(i) && !IsFakeClient(i))
        {
            players++;
        }
    }

    JSONObject payload = new JSONObject();
    payload.SetString("current_map", currentMap);
    payload.SetInt("players_count", players);
    if (g_bMatchActive && g_sCurrentMatchCode[0] != '\0')
    {
        payload.SetString("match_code", g_sCurrentMatchCode);
    }

    HTTPRequest req = BuildApiRequest("/heartbeat", true);
    if (req != null)
    {
        req.Post(payload, OnHeartbeatPosted);
    }
    delete payload;

    return Plugin_Continue;
}

public void OnHeartbeatPosted(HTTPResponse response, any value, const char[] error)
{
}

// ============================================================================
// WHITELIST 4 VARIANTES STEAMID, TRAVA ESTRITA DE LADOS (TR/CT) E ATRIBUICAO
// ============================================================================

int GetRosterTargetSide(int rosterIdx)
{
    if (rosterIdx < 0 || rosterIdx >= g_iRosterCount)
    {
        return 0;
    }

    if (g_iRosterCustomSide[rosterIdx] == CS_TEAM_CT || g_iRosterCustomSide[rosterIdx] == CS_TEAM_T)
    {
        if (!g_bSidesSwapped)
        {
            return g_iRosterCustomSide[rosterIdx];
        }
        return (g_iRosterCustomSide[rosterIdx] == CS_TEAM_CT) ? CS_TEAM_T : CS_TEAM_CT;
    }

    return StrEqual(g_sRosterTeam[rosterIdx], "A", false) ? g_iTeamASide : g_iTeamBSide;
}

void ForceClientToAssignedSide(int client, bool notifyPlayer = false)
{
    if (!g_bMatchActive || client <= 0 || client > MaxClients || !IsClientInGame(client) || IsFakeClient(client))
    {
        return;
    }

    // Fecha o painel VGUI de selecao de time caso esteja aberto na tela do cliente
    ShowVGUIPanel(client, "team", _, false);

    int idx = FindRosterIndexByClient(client);
    if (idx == -1)
    {
        // Admin nao escalado fica travado em espectador
        if (GetClientTeam(client) != CS_TEAM_SPECTATOR)
        {
            ChangeClientTeam(client, CS_TEAM_SPECTATOR);
        }
        return;
    }

    int targetTeam = GetRosterTargetSide(idx);
    if (targetTeam != CS_TEAM_CT && targetTeam != CS_TEAM_T)
    {
        return;
    }

    int currentTeam = GetClientTeam(client);
    if (currentTeam != targetTeam)
    {
        if (currentTeam <= CS_TEAM_SPECTATOR)
        {
            ChangeClientTeam(client, targetTeam);
        }
        else
        {
            CS_SwitchTeam(client, targetTeam);
        }

        CS_UpdateClientModel(client);

        if (!g_bMatchLive)
        {
            CreateTimer(0.15, Timer_RespawnInWarmup, GetClientUserId(client), TIMER_FLAG_NO_MAPCHANGE);
        }

        if (notifyPlayer)
        {
            bool isTeamA = StrEqual(g_sRosterTeam[idx], "A", false);
            PrintToChat(
                client,
                " \x04[FUSION]\x01 Voce foi travado no lado \x03%s\x01 (%s) conforme o veto da partida.",
                targetTeam == CS_TEAM_CT ? "CT" : "TR",
                isTeamA ? g_sTeamAName : g_sTeamBName
            );

            if (g_cvEloEnabled.BoolValue)
            {
                PrintToChat(
                    client,
                    " \x04[FUSION ELO]\x01 Seu Elo: \x03%d\x01 (Nivel \x04%d\x01) | Digite \x04!elo\x01 para ver os detalhes da partida.",
                    g_iRosterElo[idx],
                    GetEloLevel(g_iRosterElo[idx])
                );
            }
        }
    }
    else if (!g_bMatchLive && !IsPlayerAlive(client))
    {
        CreateTimer(0.2, Timer_RespawnInWarmup, GetClientUserId(client), TIMER_FLAG_NO_MAPCHANGE);
    }
}

public Action Timer_RespawnInWarmup(Handle timer, int userId)
{
    int client = GetClientOfUserId(userId);
    if (client <= 0 || !IsClientInGame(client) || !g_bMatchActive || g_bMatchLive)
    {
        return Plugin_Stop;
    }

    int team = GetClientTeam(client);
    if ((team == CS_TEAM_CT || team == CS_TEAM_T) && !IsPlayerAlive(client))
    {
        CS_RespawnPlayer(client);
    }
    return Plugin_Stop;
}

void AssignAllConnectedPlayersToSides(bool notifyPlayers)
{
    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientInGame(i) && !IsFakeClient(i))
        {
            ForceClientToAssignedSide(i, notifyPlayers);
        }
    }
}

public Action Timer_EnforceTeams(Handle timer)
{
    if (!g_bMatchActive)
    {
        return Plugin_Continue;
    }

    AssignAllConnectedPlayersToSides(false);
    return Plugin_Continue;
}

int FindRosterIndexByAuthString(const char[] authStr)
{
    if (authStr[0] == '\0')
    {
        return -1;
    }

    for (int i = 0; i < g_iRosterCount; i++)
    {
        if (StrEqual(authStr, g_sRosterSteam1_0[i], false) ||
            StrEqual(authStr, g_sRosterSteam1_1[i], false) ||
            StrEqual(authStr, g_sRosterSteam0_0[i], false) ||
            StrEqual(authStr, g_sRosterSteam0_1[i], false) ||
            StrEqual(authStr, g_sRosterSteamId64[i], false))
        {
            return i;
        }
    }

    return -1;
}

int FindRosterIndexByAccountId(int accountId)
{
    if (accountId == 0)
    {
        return -1;
    }

    for (int i = 0; i < g_iRosterCount; i++)
    {
        if (g_iRosterAccountId[i] == accountId)
        {
            return i;
        }
    }

    int targetZ = (accountId >>> 1);
    for (int i = 0; i < g_iRosterCount; i++)
    {
        if (g_iRosterAccountId[i] != 0 && (g_iRosterAccountId[i] >>> 1) == targetZ)
        {
            return i;
        }
    }

    return -1;
}

int FindRosterIndexByClient(int client)
{
    if (client <= 0 || client > MaxClients || !IsClientConnected(client) || IsFakeClient(client))
    {
        return -1;
    }

    if (g_iClientRosterIndex[client] != -1)
    {
        return g_iClientRosterIndex[client];
    }

    char authSteam2[32];
    if (GetClientAuthId(client, AuthId_Steam2, authSteam2, sizeof(authSteam2), false))
    {
        int idx = FindRosterIndexByAuthString(authSteam2);
        if (idx != -1)
        {
            g_iClientRosterIndex[client] = idx;
            return idx;
        }
    }

    char authSteam64[32];
    if (GetClientAuthId(client, AuthId_SteamID64, authSteam64, sizeof(authSteam64), false))
    {
        int idx = FindRosterIndexByAuthString(authSteam64);
        if (idx != -1)
        {
            g_iClientRosterIndex[client] = idx;
            return idx;
        }
    }

    int accountId = GetSteamAccountID(client);
    if (accountId == 0 && authSteam2[0] != '\0')
    {
        accountId = SteamIdToAccountId(authSteam2);
    }

    int idx = FindRosterIndexByAccountId(accountId);
    g_iClientRosterIndex[client] = idx;
    return idx;
}

void RefreshConnectedClientsCache()
{
    for (int i = 0; i < g_iRosterCount; i++)
    {
        g_bRosterConnected[i] = false;
    }

    for (int c = 1; c <= MaxClients; c++)
    {
        g_iClientRosterIndex[c] = -1;
        if (IsClientConnected(c) && !IsFakeClient(c))
        {
            int idx = FindRosterIndexByClient(c);
            if (idx != -1)
            {
                g_bRosterConnected[idx] = true;
            }
        }
    }
}

void EnforceWhitelistAllClients()
{
    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsClientConnected(i) || IsFakeClient(i))
        {
            continue;
        }

        if (FindRosterIndexByClient(i) == -1 && !CheckCommandAccess(i, "sm_admin", ADMFLAG_GENERIC))
        {
            KickClient(i, "[FUSION] Servidor reservado para uma partida competitiva.");
        }
    }
}

public void OnClientConnected(int client)
{
    if (client > 0 && client <= MaxClients)
    {
        g_iClientRosterIndex[client] = -1;
    }
}

public void OnClientAuthorized(int client, const char[] auth)
{
    if (client <= 0 || client > MaxClients || IsFakeClient(client))
    {
        return;
    }

    int idx = FindRosterIndexByAuthString(auth);
    if (idx == -1)
    {
        int accountId = SteamIdToAccountId(auth);
        if (accountId == 0)
        {
            accountId = GetSteamAccountID(client);
        }
        idx = FindRosterIndexByAccountId(accountId);
    }

    g_iClientRosterIndex[client] = idx;

    if (g_bMatchActive && idx != -1)
    {
        g_bRosterConnected[idx] = true;
        if (IsClientInGame(client))
        {
            ForceClientToAssignedSide(client, true);
        }
    }
}

public void OnClientPutInServer(int client)
{
    if (client <= 0 || client > MaxClients || IsFakeClient(client))
    {
        return;
    }

    if (g_bMatchActive)
    {
        ShowVGUIPanel(client, "team", _, false);
        ForceClientToAssignedSide(client, true);
        CreateTimer(0.3, Timer_AssignPlayerTeam, GetClientUserId(client), TIMER_FLAG_NO_MAPCHANGE);
    }
}

public void OnClientPostAdminCheck(int client)
{
    if (!g_bMatchActive || IsFakeClient(client))
    {
        return;
    }

    int idx = FindRosterIndexByClient(client);
    if (idx == -1)
    {
        if (!CheckCommandAccess(client, "sm_admin", ADMFLAG_GENERIC))
        {
            KickClient(client, "[FUSION] Voce nao esta escalado para esta partida competitiva.");
        }
        else
        {
            ForceClientToAssignedSide(client, false);
        }
        return;
    }

    g_bRosterConnected[idx] = true;

    char liveName[64];
    GetClientName(client, liveName, sizeof(liveName));
    SanitizeSqlText(liveName, liveName, sizeof(liveName));
    if (liveName[0] != '\0')
    {
        strcopy(g_sRosterName[idx], sizeof(g_sRosterName[]), liveName);
    }

    SendPlayerConnectionEvent("player_connect", g_sRosterSteamId64[idx], "");

    ForceClientToAssignedSide(client, true);
    CreateTimer(0.3, Timer_AssignPlayerTeam, GetClientUserId(client), TIMER_FLAG_NO_MAPCHANGE);

    if (!g_bMatchLive && AreAllPlayersConnected())
    {
        PrintToChatAll(" \x04[FUSION]\x01 Todos os %d jogadores conectaram! Iniciando partida em 5 segundos...", g_iRosterCount);
        CreateTimer(5.0, Timer_DelayedLiveStart, _, TIMER_FLAG_NO_MAPCHANGE);
    }
}

public void OnClientDisconnect(int client)
{
    if (client <= 0 || client > MaxClients || IsFakeClient(client))
    {
        return;
    }

    int idx = g_iClientRosterIndex[client];
    g_iClientRosterIndex[client] = -1;

    if (!g_bMatchActive || idx == -1)
    {
        return;
    }

    g_bRosterConnected[idx] = false;
    SendPlayerConnectionEvent("player_disconnect", g_sRosterSteamId64[idx], "client_disconnect");
}

public Action Timer_AssignPlayerTeam(Handle timer, int userId)
{
    int client = GetClientOfUserId(userId);
    if (client <= 0 || !IsClientInGame(client) || !g_bMatchActive)
    {
        return Plugin_Stop;
    }

    ForceClientToAssignedSide(client, false);
    return Plugin_Stop;
}

public Action Listener_TeamCommands(int client, const char[] command, int argc)
{
    if (client <= 0 || client > MaxClients || IsFakeClient(client))
    {
        return Plugin_Continue;
    }

    char pendingCode[64];
    g_cvMatchCode.GetString(pendingCode, sizeof(pendingCode));
    TrimString(pendingCode);

    if (!g_bMatchActive && pendingCode[0] == '\0')
    {
        return Plugin_Continue;
    }

    if (!IsClientInGame(client))
    {
        return Plugin_Handled;
    }

    ShowVGUIPanel(client, "team", _, false);

    if (!g_bMatchActive)
    {
        PrintToChat(client, " \x04[FUSION]\x01 Carregando dados da partida, aguarde um instante...");
        return Plugin_Handled;
    }

    int idx = FindRosterIndexByClient(client);
    if (idx == -1)
    {
        if (GetClientTeam(client) != CS_TEAM_SPECTATOR)
        {
            ChangeClientTeam(client, CS_TEAM_SPECTATOR);
        }
        PrintToChat(client, " \x04[FUSION]\x01 Apenas jogadores escalados podem entrar nos times.");
        return Plugin_Handled;
    }

    int targetTeam = GetRosterTargetSide(idx);
    if (GetClientTeam(client) != targetTeam)
    {
        ForceClientToAssignedSide(client, true);
    }
    else
    {
        PrintToChat(
            client,
            " \x04[FUSION]\x01 Seu time esta travado no lado \x03%s\x01 (%s) pelo veto.",
            targetTeam == CS_TEAM_CT ? "CT" : "TR",
            StrEqual(g_sRosterTeam[idx], "A", false) ? g_sTeamAName : g_sTeamBName
        );
    }

    return Plugin_Handled;
}

public Action Event_PlayerTeamPre(Event event, const char[] name, bool dontBroadcast)
{
    if (!g_bMatchActive || event.GetBool("disconnect"))
    {
        return Plugin_Continue;
    }

    int userId = event.GetInt("userid");
    int client = GetClientOfUserId(userId);
    if (client <= 0 || !IsClientInGame(client) || IsFakeClient(client))
    {
        return Plugin_Continue;
    }

    int idx = FindRosterIndexByClient(client);
    int newTeam = event.GetInt("team");
    int targetTeam = (idx != -1) ? GetRosterTargetSide(idx) : CS_TEAM_SPECTATOR;

    if (newTeam != targetTeam)
    {
        event.BroadcastDisabled = true;
        RequestFrame(Frame_EnforceClientSide, userId);
    }

    return Plugin_Continue;
}

public void Event_PlayerTeamPost(Event event, const char[] name, bool dontBroadcast)
{
    if (!g_bMatchActive || event.GetBool("disconnect"))
    {
        return;
    }

    int userId = event.GetInt("userid");
    int client = GetClientOfUserId(userId);
    if (client <= 0 || !IsClientInGame(client) || IsFakeClient(client))
    {
        return;
    }

    int idx = FindRosterIndexByClient(client);
    int newTeam = event.GetInt("team");
    int targetTeam = (idx != -1) ? GetRosterTargetSide(idx) : CS_TEAM_SPECTATOR;

    if (newTeam != targetTeam)
    {
        RequestFrame(Frame_EnforceClientSide, userId);
    }
}

public void Frame_EnforceClientSide(int userId)
{
    int client = GetClientOfUserId(userId);
    if (client > 0 && IsClientInGame(client) && g_bMatchActive)
    {
        ForceClientToAssignedSide(client, true);
    }
}

bool AreAllPlayersConnected()
{
    if (g_iRosterCount <= 0)
    {
        return false;
    }

    for (int i = 0; i < g_iRosterCount; i++)
    {
        if (!g_bRosterConnected[i])
        {
            return false;
        }
    }

    return true;
}

// ============================================================================
// WARMUP, NO-SHOW TIMEOUT (COM RELOGIO REAL) E INICIO AO VIVO
// ============================================================================

void UpdateScoreboardTeamNames()
{
    if (g_iTeamASide == CS_TEAM_CT)
    {
        ServerCommand("mp_teamname_1 \"%s\"", g_sTeamAName);
        ServerCommand("mp_teamname_2 \"%s\"", g_sTeamBName);
    }
    else
    {
        ServerCommand("mp_teamname_1 \"%s\"", g_sTeamBName);
        ServerCommand("mp_teamname_2 \"%s\"", g_sTeamAName);
    }
}

void ApplyWarmupConfig()
{
    UpdateScoreboardTeamNames();
    SetTeamMenuDisabled(true);
    ServerCommand("mp_limitteams 0");
    ServerCommand("mp_autoteambalance 0");
    ServerCommand("mp_warmuptime %d", g_iConnectTimeout);
    ServerCommand("mp_warmup_pausetimer 1");
    ServerCommand("mp_warmup_start");
}

void StartNoShowCountdown()
{
    if (g_hNoShowTimer != null)
    {
        delete g_hNoShowTimer;
    }

    if (g_iNoShowDeadline <= 0)
    {
        g_iNoShowDeadline = GetTime() + g_iConnectTimeout;
    }

    g_hNoShowTimer = CreateTimer(5.0, Timer_CheckNoShow, _, TIMER_REPEAT | TIMER_FLAG_NO_MAPCHANGE);
}

public Action Timer_CheckNoShow(Handle timer)
{
    if (!g_bMatchActive || g_bMatchLive)
    {
        g_hNoShowTimer = null;
        return Plugin_Stop;
    }

    if (GetTime() < g_iNoShowDeadline)
    {
        return Plugin_Continue;
    }

    g_hNoShowTimer = null;

    if (!AreAllPlayersConnected())
    {
        PrintToChatAll(" \x02[FUSION]\x01 Tempo limite de conexao esgotado. Cancelando partida por No-Show...");

        JSONObject payload = new JSONObject();
        payload.SetString("event", "no_show");
        payload.SetString("reason", "Tempo limite de conexao ao servidor excedido.");

        SendMatchEvent(payload);
        delete payload;

        LockServerPassword();
        KickAllNonAdmins("[FUSION] Partida cancelada por No-Show (tempo de conexao esgotado).");
        ResetMatchState();
    }

    return Plugin_Stop;
}

public Action Timer_DelayedLiveStart(Handle timer)
{
    if (g_bMatchActive && !g_bMatchLive && AreAllPlayersConnected())
    {
        StartLiveMatch();
    }
    return Plugin_Stop;
}

void StartLiveMatch()
{
    if (g_hNoShowTimer != null)
    {
        delete g_hNoShowTimer;
        g_hNoShowTimer = null;
    }

    g_bMatchLive = true;
    g_bSidesSwapped = false;
    g_bEloCalculated = false;
    g_bDbMatchSaved = false;
    g_iTeamASide = g_iInitialTeamASide;
    g_iTeamBSide = g_iInitialTeamBSide;

    RecalculateTeamEloMetrics();
    UpdateScoreboardTeamNames();
    AssignAllConnectedPlayersToSides(false);

    ServerCommand("mp_limitteams 0");
    ServerCommand("mp_autoteambalance 0");
    ServerCommand("mp_warmup_pausetimer 0");
    ServerCommand("mp_warmup_end");
    ServerCommand("mp_maxrounds 30");
    ServerCommand("mp_halftime 1");
    ServerCommand("mp_overtime_enable 1");
    ServerCommand("mp_overtime_maxrounds 6");
    ServerCommand("mp_restartgame 3");

    PrintToChatAll(" \x04[FUSION]\x01 Match Started, Good Luck.");

    if (g_cvEloEnabled.BoolValue)
    {
        PrintToChatAll(
            " \x04[FUSION ELO]\x01 \x03%s\x01 (\x04%.0f\x01 Elo) vs \x03%s\x01 (\x04%.0f\x01 Elo) | Probabilidade: \x04%.0f%%\x01 / \x04%.0f%%",
            g_sTeamAName,
            g_fTeamAAvgElo,
            g_sTeamBName,
            g_fTeamBAvgElo,
            g_fTeamAWinProb * 100.0,
            (1.0 - g_fTeamAWinProb) * 100.0
        );
    }

    JSONObject payload = new JSONObject();
    payload.SetString("event", "match_live");
    SendMatchEvent(payload);
    delete payload;
}

// ============================================================================
// TELEMETRIA DE ROUNDS, HALFTIME, ESTATISTICAS, ELO & GRAVACAO MYSQL
// ============================================================================

public void Event_PhaseEnd(Event event, const char[] name, bool dontBroadcast)
{
    if (!g_bMatchActive || !g_bMatchLive || g_bSidesSwapped)
    {
        return;
    }

    g_bSidesSwapped = true;
    int prevA = g_iTeamASide;
    g_iTeamASide = g_iTeamBSide;
    g_iTeamBSide = prevA;

    UpdateScoreboardTeamNames();
}

public void Event_RoundEnd(Event event, const char[] name, bool dontBroadcast)
{
    if (!g_bMatchActive || !g_bMatchLive)
    {
        return;
    }

    int scoreA = GetTeamScore(g_iTeamASide);
    int scoreB = GetTeamScore(g_iTeamBSide);

    JSONObject payload = new JSONObject();
    payload.SetString("event", "round_end");
    payload.SetInt("team_a_score", scoreA);
    payload.SetInt("team_b_score", scoreB);

    SendMatchEvent(payload);
    delete payload;
}

public void Event_PlayerDeath(Event event, const char[] name, bool dontBroadcast)
{
    if (!g_bMatchActive || !g_bMatchLive)
    {
        return;
    }

    int victim = GetClientOfUserId(event.GetInt("userid"));
    int attacker = GetClientOfUserId(event.GetInt("attacker"));
    int assister = GetClientOfUserId(event.GetInt("assister"));
    bool headshot = event.GetBool("headshot");

    int victimIdx = FindRosterIndexByClient(victim);
    if (victimIdx != -1)
    {
        g_iStatDeaths[victimIdx]++;
    }

    int attackerIdx = FindRosterIndexByClient(attacker);
    if (attackerIdx != -1 && attacker != victim)
    {
        g_iStatKills[attackerIdx]++;
        if (headshot)
        {
            g_iStatHeadshots[attackerIdx]++;
        }
    }

    int assisterIdx = FindRosterIndexByClient(assister);
    if (assisterIdx != -1 && assister != attacker && assister != victim)
    {
        g_iStatAssists[assisterIdx]++;
    }
}

public void Event_PlayerHurt(Event event, const char[] name, bool dontBroadcast)
{
    if (!g_bMatchActive || !g_bMatchLive)
    {
        return;
    }

    int victim = GetClientOfUserId(event.GetInt("userid"));
    int attacker = GetClientOfUserId(event.GetInt("attacker"));
    int dmg = event.GetInt("dmg_health");

    if (dmg <= 0 || attacker == victim)
    {
        return;
    }

    int attackerIdx = FindRosterIndexByClient(attacker);
    if (attackerIdx != -1)
    {
        g_iStatDamage[attackerIdx] += dmg;
    }
}

public void Event_RoundMvp(Event event, const char[] name, bool dontBroadcast)
{
    if (!g_bMatchActive || !g_bMatchLive)
    {
        return;
    }

    int client = GetClientOfUserId(event.GetInt("userid"));
    int idx = FindRosterIndexByClient(client);
    if (idx != -1)
    {
        g_iStatMvps[idx]++;
    }
}

public void Event_MatchEnd(Event event, const char[] name, bool dontBroadcast)
{
    if (!g_bMatchActive || !g_bMatchLive || g_bResultSubmitted)
    {
        return;
    }

    g_bResultSubmitted = true;

    int scoreA = GetTeamScore(g_iTeamASide);
    int scoreB = GetTeamScore(g_iTeamBSide);
    int totalRounds = scoreA + scoreB;
    if (totalRounds < 1)
    {
        totalRounds = 1;
    }

    char winnerTeam[8];
    if (scoreA > scoreB)
    {
        strcopy(winnerTeam, sizeof(winnerTeam), "A");
    }
    else if (scoreB > scoreA)
    {
        strcopy(winnerTeam, sizeof(winnerTeam), "B");
    }
    else
    {
        strcopy(winnerTeam, sizeof(winnerTeam), "draw");
    }

    // Sincroniza estatisticas e nickname limpo com o placar oficial antes de calcular Elo e salvar no MySQL
    for (int i = 0; i < g_iRosterCount; i++)
    {
        for (int c = 1; c <= MaxClients; c++)
        {
            if (IsClientInGame(c) && !IsFakeClient(c) && FindRosterIndexByClient(c) == i)
            {
                char curName[64];
                GetClientName(c, curName, sizeof(curName));
                SanitizeSqlText(curName, curName, sizeof(curName));
                if (curName[0] != '\0')
                {
                    strcopy(g_sRosterName[i], sizeof(g_sRosterName[]), curName);
                }

                int sbKills = GetClientFrags(c);
                int sbDeaths = GetClientDeaths(c);
                int sbAssists = CS_GetClientAssists(c);
                int sbMvps = CS_GetMVPCount(c);

                if (sbKills > g_iStatKills[i]) g_iStatKills[i] = sbKills;
                if (sbDeaths > g_iStatDeaths[i]) g_iStatDeaths[i] = sbDeaths;
                if (sbAssists > g_iStatAssists[i]) g_iStatAssists[i] = sbAssists;
                if (sbMvps > g_iStatMvps[i]) g_iStatMvps[i] = sbMvps;
                break;
            }
        }
    }

    // Executa calculo matematico completo de Elo + Performance Individual
    CalculateMatchElo(scoreA, scoreB);
    AnnounceMatchEloSummary();

    // Persiste todos os dados no banco de dados MySQL via transacao atomica
    SaveMatchResultsToDatabase(scoreA, scoreB, winnerTeam);

    JSONArray playersArray = new JSONArray();

    for (int i = 0; i < g_iRosterCount; i++)
    {
        float adr = float(g_iStatDamage[i]) / float(totalRounds);
        float kdr = (g_iStatDeaths[i] > 0) ? (float(g_iStatKills[i]) / float(g_iStatDeaths[i])) : float(g_iStatKills[i]);
        float hsPct = (g_iStatKills[i] > 0) ? ((float(g_iStatHeadshots[i]) * 100.0) / float(g_iStatKills[i])) : 0.0;

        JSONObject pObj = new JSONObject();
        pObj.SetString("steamid64", g_sRosterSteamId64[i]);
        pObj.SetString("steamid_1", g_sRosterSteam2_1[i]);
        pObj.SetString("steamid_0", g_sRosterSteam2_0[i]);
        pObj.SetInt("kills", g_iStatKills[i]);
        pObj.SetInt("deaths", g_iStatDeaths[i]);
        pObj.SetInt("assists", g_iStatAssists[i]);
        pObj.SetFloat("kdr", kdr);
        pObj.SetInt("headshots", g_iStatHeadshots[i]);
        pObj.SetFloat("hs_percent", hsPct);
        pObj.SetInt("mvps", g_iStatMvps[i]);
        pObj.SetInt("damage", g_iStatDamage[i]);
        pObj.SetFloat("adr", adr);
        pObj.SetFloat("rating", g_fRosterPerfRating[i]);
        pObj.SetInt("elo_before", g_iRosterElo[i]);
        pObj.SetInt("elo_delta", g_iRosterEloDelta[i]);
        pObj.SetInt("elo_after", g_iRosterEloAfter[i]);
        pObj.SetInt("elo_level", GetEloLevel(g_iRosterEloAfter[i]));

        playersArray.Push(pObj);
        delete pObj;
    }

    JSONObject root = new JSONObject();
    root.SetInt("team_a_score", scoreA);
    root.SetInt("team_b_score", scoreB);
    root.SetString("winner_team", winnerTeam);
    root.SetFloat("team_a_avg_elo", g_fTeamAAvgElo);
    root.SetFloat("team_b_avg_elo", g_fTeamBAvgElo);
    root.SetFloat("team_a_win_prob", g_fTeamAWinProb);
    root.Set("players", playersArray);

    char endpoint[128];
    Format(endpoint, sizeof(endpoint), "/matches/%s/result", g_sCurrentMatchCode);

    HTTPRequest req = BuildApiRequest(endpoint, true);
    if (req != null)
    {
        req.Post(root, OnMatchResultSubmitted);
    }
    else
    {
        g_bResultSubmitted = false;
    }

    delete playersArray;
    delete root;
}

public void OnMatchResultSubmitted(HTTPResponse response, any value, const char[] error)
{
    if (response.Status == HTTPStatus_OK)
    {
        PrintToServer("[FUSION] Resultado final e Elo da partida %s consolidados com sucesso.", g_sCurrentMatchCode);
        PrintToChatAll(" \x04[FUSION]\x01 Partida finalizada! Voce sera desconectado em 10 segundos.");
        CreateTimer(10.0, Timer_CleanupAfterMatch, _, TIMER_FLAG_NO_MAPCHANGE);
    }
    else
    {
        LogError("[FUSION] Erro ao enviar resultado final (HTTP %d): %s", response.Status, error);
        g_bResultSubmitted = false;
    }
}

public Action Timer_CleanupAfterMatch(Handle timer)
{
    LockServerPassword();
    KickAllNonAdmins("[FUSION] Partida encerrada. Confira os resultados no site!");
    ResetMatchState();
    return Plugin_Stop;
}

void SendPlayerConnectionEvent(const char[] eventName, const char[] steamId64, const char[] reason)
{
    if (!g_bMatchActive || g_sCurrentMatchCode[0] == '\0')
    {
        return;
    }

    JSONObject payload = new JSONObject();
    payload.SetString("event", eventName);
    payload.SetString("steamid64", steamId64);
    if (reason[0] != '\0')
    {
        payload.SetString("reason", reason);
    }

    SendMatchEvent(payload);
    delete payload;
}

void SendMatchEvent(JSONObject payload)
{
    if (g_sCurrentMatchCode[0] == '\0')
    {
        return;
    }

    char endpoint[128];
    Format(endpoint, sizeof(endpoint), "/matches/%s/events", g_sCurrentMatchCode);

    HTTPRequest req = BuildApiRequest(endpoint, true);
    if (req != null)
    {
        req.Post(payload, OnMatchEventPosted);
    }
}

public void OnMatchEventPosted(HTTPResponse response, any value, const char[] error)
{
    if (response.Status != HTTPStatus_OK)
    {
        LogError("[FUSION] Falha ao enviar evento de partida (HTTP %d): %s", response.Status, error);
    }
}