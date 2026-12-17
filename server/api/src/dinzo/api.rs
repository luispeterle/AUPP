//! O cliente da Dinzo (`dinzo-api.dart`: `DinzoApi`): lê, pede atualização aos bancos, renomeia e recategoriza
//! uma transação. Nada mais é gravado na Dinzo.

use std::collections::HashMap;
use std::sync::Arc;
use std::time::Duration;

use chrono::NaiveDate;
use serde_json::{Value, json};

use super::limite::Limitador;
use super::modelos::{Categoria, Conexao, Conta, Investimento, Transacao};

/// O endereço da Dinzo.
pub const BASE: &str = "https://api.dinzo.com.br";

/// Uma resposta de erro da Dinzo (`DinzoApiException`) ou a falta de rede (`DinzoOffline`).
#[derive(Debug, Clone, PartialEq)]
pub enum ErroDinzo {
    Api { status: Option<u16>, codigo: String, mensagem: String },
    Fora(String),
}

impl std::fmt::Display for ErroDinzo {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            ErroDinzo::Api { codigo, mensagem, .. } => write!(f, "A Dinzo respondeu com erro ({codigo}): {mensagem}"),
            ErroDinzo::Fora(m) => write!(f, "Sem conexão com a Dinzo: {m}"),
        }
    }
}

fn dia(d: NaiveDate) -> String {
    d.format("%Y-%m-%d").to_string()
}

fn lista(j: &Value, k: &str) -> Vec<Value> {
    j.get(k).and_then(Value::as_array).cloned().unwrap_or_default()
}

/// Estados de uma conexão ainda atualizando (`waitForConnections`).
const OCUPADA: [&str; 6] = [
    "UPDATING",
    "CREATING",
    "LOGIN_IN_PROGRESS",
    "MERGING",
    "TRANSACTIONS_IN_PROGRESS",
    "ACCOUNTS_IN_PROGRESS",
];

pub struct Dinzo {
    chave: String,
    base: String,
    http: reqwest::Client,
    limite: Arc<Limitador>,
}

impl Dinzo {
    pub fn nova(chave: String, base: String, limite: Arc<Limitador>) -> Dinzo {
        let http = reqwest::Client::builder()
            .connect_timeout(Duration::from_secs(20))
            .timeout(Duration::from_secs(80))
            .build()
            .expect("cliente HTTP");
        Dinzo { chave, base, http, limite }
    }

    async fn pedir(&self, metodo: reqwest::Method, caminho: &str, query: &[(&str, String)], corpo: Option<Value>) -> Result<Value, ErroDinzo> {
        let mut tentativa = 0;
        loop {
            if let Some(ate) = self.limite.bloqueado_ate() {
                let hora = chrono::DateTime::from_timestamp_millis(ate)
                    .map(|t| t.with_timezone(&chrono::Local).format("%H:%M").to_string())
                    .unwrap_or_default();
                return Err(ErroDinzo::Api {
                    status: Some(429),
                    codigo: "rate_limited".into(),
                    mensagem: format!("Limite diário da Dinzo atingido; libera às {hora}"),
                });
            }
            self.limite.pegar().await;
            let aceita = if caminho == "/mcp" { "application/json, text/event-stream" } else { "application/json" };
            let mut pedido = self
                .http
                .request(metodo.clone(), format!("{}{caminho}", self.base))
                .bearer_auth(&self.chave)
                .header("Accept", aceita)
                .query(query);
            if let Some(c) = &corpo {
                pedido = pedido.json(c);
            }
            let resposta = pedido.send().await.map_err(|e| ErroDinzo::Fora(e.to_string()))?;
            let status = resposta.status().as_u16();
            let cabecalho = |n: &str| resposta.headers().get(n).and_then(|v| v.to_str().ok()).map(str::to_string);
            self.limite.anotar_servidor(cabecalho("ratelimit").as_deref());
            let depois: Option<i64> = cabecalho("retry-after").and_then(|v| v.parse().ok());
            let texto = resposta.text().await.map_err(|e| ErroDinzo::Fora(e.to_string()))?;
            // 429 num refresh é o limite do Pluggy para aquela conexão, não a nossa cota.
            let cota = status == 429 && !caminho.ends_with("/refresh");
            if cota && depois.unwrap_or(0) > 60 {
                self.limite.bloquear(depois.unwrap_or(0));
            } else if cota && tentativa < 3 {
                tentativa += 1;
                let espera = depois.unwrap_or(5);
                tracing::warn!("Limite por minuto da Dinzo em {caminho}; de novo em {espera} s");
                tokio::time::sleep(Duration::from_secs(espera as u64)).await;
                continue;
            }
            if status >= 400 {
                let problema: Value = serde_json::from_str(&texto).unwrap_or(Value::Null);
                let codigo = problema["code"].as_str().map(str::to_string).unwrap_or_else(|| format!("http_{status}"));
                let mensagem = problema["detail"].as_str().or(problema["title"].as_str()).map(str::to_string).unwrap_or(texto);
                return Err(ErroDinzo::Api { status: Some(status), codigo, mensagem });
            }
            if texto.starts_with("event:") || texto.starts_with("data:") {
                let dados: String = texto.lines().filter_map(|l| l.strip_prefix("data:")).map(str::trim).collect();
                return serde_json::from_str(&dados).map_err(|e| ErroDinzo::Fora(e.to_string()));
            }
            return Ok(if texto.is_empty() { Value::Null } else { serde_json::from_str(&texto).map_err(|e| ErroDinzo::Fora(e.to_string()))? });
        }
    }

    async fn ler(&self, caminho: &str, query: &[(&str, String)]) -> Result<Value, ErroDinzo> {
        self.pedir(reqwest::Method::GET, caminho, query, None).await
    }

    pub async fn contas(&self) -> Result<Vec<Conta>, ErroDinzo> {
        Ok(lista(&self.ler("/v1/accounts", &[]).await?, "data").iter().map(Conta::de).collect())
    }

    /// As contas como a Dinzo manda (`accountsRaw`).
    pub async fn contas_brutas(&self) -> Result<Vec<Value>, ErroDinzo> {
        Ok(lista(&self.ler("/v1/accounts", &[]).await?, "data"))
    }

    /// As categorias como a Dinzo manda.
    pub async fn categorias_brutas(&self) -> Result<Vec<Value>, ErroDinzo> {
        Ok(lista(&self.ler("/v1/categories", &[]).await?, "data"))
    }

    pub async fn categorias(&self) -> Result<Vec<Categoria>, ErroDinzo> {
        Ok(lista(&self.ler("/v1/categories", &[]).await?, "data").iter().map(Categoria::de).collect())
    }

    /// As transações de [de] a [ate], em janelas de um ano, página por página. A Dinzo deixa de fora parte das
    /// transações do dia pedido em `from`: cada janela começa um dia antes, e fica só o que é de [de] a [ate], uma vez.
    pub async fn transacoes(&self, de: NaiveDate, ate: NaiveDate) -> Result<Vec<Transacao>, ErroDinzo> {
        let mut todas: Vec<Transacao> = Vec::new();
        let mut vistas = std::collections::HashSet::new();
        let (primeiro, ultimo) = (dia(de), dia(ate));
        let mut inicio = de;
        while inicio <= ate {
            let fim = (inicio + chrono::Duration::days(365)).min(ate);
            let mut cursor: Option<String> = None;
            loop {
                let mut q = vec![
                    ("from", dia(inicio - chrono::Duration::days(1))),
                    ("to", dia(fim)),
                    ("view", "ledger".to_string()),
                    ("limit", "100".to_string()),
                ];
                if let Some(c) = &cursor {
                    q.push(("cursor", c.clone()));
                }
                let j = self.ler("/v1/transactions", &q).await?;
                todas.extend(
                    lista(&j, "data")
                        .iter()
                        .map(Transacao::de)
                        .filter(|t| t.data >= primeiro && t.data <= ultimo && vistas.insert(t.id.clone())),
                );
                cursor = if j["has_more"] == true { j["next_cursor"].as_str().map(str::to_string) } else { None };
                if cursor.is_none() {
                    break;
                }
            }
            inicio = fim + chrono::Duration::days(1);
        }
        Ok(todas)
    }

    /// As posições de agora, sem as arquivadas (`investmentsNow`).
    pub async fn investimentos_agora(&self) -> Result<Vec<Investimento>, ErroDinzo> {
        Ok(lista(&self.ler("/v1/investments", &[]).await?, "data")
            .iter()
            .filter(|r| r["archived"] != true)
            .map(Investimento::de)
            .collect())
    }

    pub async fn ids_dos_investimentos(&self) -> Result<Vec<String>, ErroDinzo> {
        Ok(lista(&self.ler("/v1/investments", &[]).await?, "data")
            .iter()
            .filter(|r| r["archived"] != true)
            .map(|r| match &r["id"] {
                Value::String(s) => s.clone(),
                outro => outro.to_string(),
            })
            .collect())
    }

    /// Uma posição com as movimentações (`investment`).
    pub async fn investimento(&self, id: &str) -> Result<Value, ErroDinzo> {
        self.ler(&format!("/v1/investments/{id}"), &[]).await
    }

    /// Onde cada posição está (pelo MCP: a API REST não diz): id e chave do ativo → (conexão, corretora).
    pub async fn corretoras(&self) -> Result<HashMap<String, (Option<String>, String)>, ErroDinzo> {
        let corpo = json!({"jsonrpc": "2.0", "id": 1, "method": "tools/call",
            "params": {"name": "listar_investimentos", "arguments": {"incluir_arquivados": true}}});
        let j = self.pedir(reqwest::Method::POST, "/mcp", &[], Some(corpo)).await?;
        let resultado = &j["result"];
        if resultado.is_null() || resultado["isError"] == true {
            let erro = if j["error"].is_null() { resultado["content"].to_string() } else { j["error"].to_string() };
            return Err(ErroDinzo::Api {
                status: None,
                codigo: "mcp_error".into(),
                mensagem: erro,
            });
        }
        let conteudo = if resultado["structuredContent"].is_object() {
            resultado["structuredContent"].clone()
        } else {
            serde_json::from_str(resultado["content"][0]["text"].as_str().unwrap_or("{}")).unwrap_or(Value::Null)
        };
        let mut onde = HashMap::new();
        for r in lista(&conteudo, "investments") {
            let Some(corretora) = r["connection"]["connector_name"].as_str() else { continue };
            let lugar = (r["connection"]["id"].as_str().map(str::to_string), corretora.to_string());
            let id = match &r["id"] {
                Value::String(s) => s.clone(),
                outro => outro.to_string(),
            };
            onde.insert(id, lugar.clone());
            if let Some(chave) = r["asset_key"].as_str() {
                onde.entry(chave.to_string()).or_insert(lugar);
            }
        }
        Ok(onde)
    }

    /// O perfil (`me`).
    pub async fn eu(&self) -> Result<Value, ErroDinzo> {
        self.ler("/v1/me", &[]).await
    }

    pub async fn visao_geral(&self) -> Result<Value, ErroDinzo> {
        self.ler("/v1/overview", &[]).await
    }

    pub async fn faturas(&self, cartao: &str, de: NaiveDate, ate: NaiveDate) -> Result<Vec<Value>, ErroDinzo> {
        Ok(lista(&self.ler(&format!("/v1/cards/{cartao}/bills"), &[("from", dia(de)), ("to", dia(ate))]).await?, "bills"))
    }

    pub async fn assinaturas(&self) -> Result<Vec<Value>, ErroDinzo> {
        Ok(lista(&self.ler("/v1/subscriptions", &[]).await?, "data"))
    }

    /// Proventos da B3 (`investmentIncome`): vazio quando a Dinzo diz que não tem.
    pub async fn proventos(&self, de: NaiveDate, ate: NaiveDate) -> Result<Vec<Value>, ErroDinzo> {
        let j = self.ler("/v1/investments/income", &[("from", dia(de)), ("to", dia(ate))]).await?;
        Ok(if j["available"] == false { Vec::new() } else { lista(&j, "data") })
    }

    pub async fn renomear(&self, id: &str, descricao: &str) -> Result<(), ErroDinzo> {
        self.pedir(reqwest::Method::PATCH, &format!("/v1/transactions/{id}"), &[], Some(json!({"description": descricao})))
            .await
            .map(|_| ())
    }

    pub async fn mudar_categoria(&self, id: &str, categoria: Option<&str>) -> Result<(), ErroDinzo> {
        self.pedir(reqwest::Method::PATCH, &format!("/v1/transactions/{id}"), &[], Some(json!({"category_id": categoria})))
            .await
            .map(|_| ())
    }

    pub async fn conexoes(&self) -> Result<Vec<Conexao>, ErroDinzo> {
        Ok(lista(&self.ler("/v1/open-finance/connections", &[]).await?, "data").iter().map(Conexao::de).collect())
    }

    /// Pede a cada conexão para atualizar; devolve as que precisam da pessoa (`refreshConnections`).
    pub async fn atualizar_conexoes(&self, incluir: impl Fn(&Conexao) -> bool) -> Result<Vec<String>, ErroDinzo> {
        let mut atencao = Vec::new();
        for c in self.conexoes().await? {
            // Sobras de conexões abandonadas: nenhuma conta, nada a atualizar.
            if c.contas.is_empty() || !incluir(&c) {
                continue;
            }
            let nome = c.banco.clone().unwrap_or_else(|| "Conexão sem nome".into());
            if c.status == "WAITING_USER_INPUT" || c.status == "LOGIN_ERROR" {
                atencao.push(nome);
                continue;
            }
            if let Err(e) = self.pedir(reqwest::Method::POST, &format!("/v1/open-finance/connections/{}/refresh", c.id), &[], None).await {
                tracing::info!("Atualização de \"{nome}\" pulada: {e}");
            }
        }
        Ok(atencao)
    }

    /// Espera as conexões terminarem de atualizar, até [prazo].
    pub async fn esperar_conexoes(&self, prazo: Duration) -> Result<(), ErroDinzo> {
        let fim = std::time::Instant::now() + prazo;
        while std::time::Instant::now() < fim {
            let j = self.ler("/v1/open-finance/connections", &[]).await?;
            let ocupada = lista(&j, "data")
                .iter()
                .any(|c| OCUPADA.iter().any(|s| c["status"].as_str() == Some(s) || c["execution_status"].as_str() == Some(s)));
            if !ocupada {
                return Ok(());
            }
            tokio::time::sleep(Duration::from_secs(5)).await;
        }
        tracing::warn!("Conexões da Dinzo ainda atualizando depois de {} s", prazo.as_secs());
        Ok(())
    }
}

#[cfg(test)]
mod testes {
    use super::*;
    use axum::extract::Query;
    use axum::http::StatusCode;
    use axum::response::IntoResponse;
    use axum::routing::{get, post};
    use std::sync::atomic::{AtomicUsize, Ordering};

    async fn falsa(rotas: axum::Router) -> String {
        let ouvinte = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let base = format!("http://{}", ouvinte.local_addr().unwrap());
        tokio::spawn(async move { axum::serve(ouvinte, rotas).await.unwrap() });
        base
    }

    fn dinzo(base: String) -> Dinzo {
        Dinzo::nova("chave".into(), base, Arc::new(Limitador::default()))
    }

    #[tokio::test]
    async fn transacoes_paginam_ate_acabar() {
        let rotas = axum::Router::new().route(
            "/v1/transactions",
            get(|Query(q): Query<HashMap<String, String>>| async move {
                let tx = |id: &str| json!({"id": id, "date": "2026-01-02", "type": "DEBIT", "amount": 10.5, "account_id": "c1"});
                if q.get("cursor").map(String::as_str) == Some("p2") {
                    axum::Json(json!({"data": [tx("b")], "has_more": false}))
                } else {
                    axum::Json(json!({"data": [tx("a")], "has_more": true, "next_cursor": "p2"}))
                }
            }),
        );
        let d = dinzo(falsa(rotas).await);
        let dia = NaiveDate::from_ymd_opt(2026, 1, 2).unwrap();
        let lista = d.transacoes(dia, dia).await.unwrap();
        assert_eq!(lista.iter().map(|t| t.id.as_str()).collect::<Vec<_>>(), vec!["a", "b"]);
        assert_eq!(lista[0].valor, 10.5);
    }

    /// A Dinzo de verdade deixa de fora parte das transações do dia pedido em `from`.
    #[tokio::test]
    async fn o_primeiro_dia_vem_inteiro_e_cada_transacao_uma_vez() {
        let rotas = axum::Router::new().route(
            "/v1/transactions",
            get(|Query(q): Query<HashMap<String, String>>| async move {
                let (de, ate) = (q["from"].clone(), q["to"].clone());
                let todas = [
                    ("antes", "2025-12-31"),
                    ("primeiro", "2026-01-01"),
                    ("meio", "2026-06-30"),
                    ("fim", "2027-01-01"),
                    ("virada", "2027-01-02"),
                ];
                let data: Vec<Value> = todas
                    .iter()
                    .filter(|(id, d)| *d >= de.as_str() && *d <= ate.as_str() && !(*d == de && *id != "antes"))
                    .map(|(id, d)| json!({"id": id, "date": d, "type": "DEBIT", "amount": 1.0, "account_id": "c1"}))
                    .collect();
                axum::Json(json!({"data": data, "has_more": false}))
            }),
        );
        let d = dinzo(falsa(rotas).await);
        let lista = d.transacoes(NaiveDate::from_ymd_opt(2026, 1, 1).unwrap(), NaiveDate::from_ymd_opt(2027, 1, 2).unwrap()).await.unwrap();
        let mut ids: Vec<&str> = lista.iter().map(|t| t.id.as_str()).collect();
        ids.sort();
        assert_eq!(ids, ["fim", "meio", "primeiro", "virada"]);
    }

    #[tokio::test]
    async fn erro_da_dinzo_vem_com_codigo_e_detalhe() {
        let rotas = axum::Router::new().route(
            "/v1/accounts",
            get(|| async { (StatusCode::BAD_REQUEST, axum::Json(json!({"code": "invalid_key", "detail": "Chave inválida"}))).into_response() }),
        );
        let e = dinzo(falsa(rotas).await).contas().await.unwrap_err();
        assert_eq!(
            e,
            ErroDinzo::Api {
                status: Some(400),
                codigo: "invalid_key".into(),
                mensagem: "Chave inválida".into()
            }
        );
    }

    #[tokio::test]
    async fn resposta_do_mcp_em_sse() {
        let rotas = axum::Router::new().route(
            "/mcp",
            post(|| async {
                let corpo = json!({"result": {"structuredContent": {"investments": [
                    {"id": "i1", "asset_key": "k1", "connection": {"id": "con1", "connector_name": "XP"}}
                ]}}});
                format!("event: message\ndata: {corpo}\n\n")
            }),
        );
        let onde = dinzo(falsa(rotas).await).corretoras().await.unwrap();
        assert_eq!(onde["i1"], (Some("con1".to_string()), "XP".to_string()));
        assert_eq!(onde["k1"].1, "XP");
    }

    #[tokio::test]
    async fn cota_do_dia_acabou_bloqueia_sem_pedir_de_novo() {
        let pedidos = Arc::new(AtomicUsize::new(0));
        let contador = pedidos.clone();
        let rotas = axum::Router::new().route(
            "/v1/accounts",
            get(move || {
                contador.fetch_add(1, Ordering::SeqCst);
                async { (StatusCode::TOO_MANY_REQUESTS, [("retry-after", "3600")], "{}").into_response() }
            }),
        );
        let d = dinzo(falsa(rotas).await);
        assert!(d.contas().await.is_err());
        let e = d.contas().await.unwrap_err();
        assert!(matches!(e, ErroDinzo::Api { codigo, .. } if codigo == "rate_limited"));
        assert_eq!(pedidos.load(Ordering::SeqCst), 1);
    }
}
