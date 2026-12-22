//! A conexão aberta com cada aparelho: pedidos e respostas, e o aviso de que algo mudou.

use std::collections::HashMap;
use std::io::Write;
use std::sync::Arc;
use std::time::Duration;

use axum::extract::State;
use axum::extract::ws::{CloseFrame, Message, WebSocket, WebSocketUpgrade};
use axum::http::{HeaderMap, StatusCode};
use axum::response::{IntoResponse, Response};
use futures_util::{SinkExt, StreamExt};
use serde::Deserialize;
use serde_json::{Value, json};
use tokio::sync::{broadcast, mpsc};

use crate::Estado;
use crate::acesso::Sessao;
use crate::metodos::{self, Contexto};

/// Acima disto a resposta vai em gzip, num quadro binário.
const GZIP_ACIMA: usize = 16 * 1024;
#[cfg(not(test))]
const PING: Duration = Duration::from_secs(30);
#[cfg(test)]
const PING: Duration = Duration::from_millis(200);
/// Fechamento quando a sessão deixou de valer: o app volta para o login.
pub const FECHA_SESSAO: u16 = 4401;

/// Um canal por espaço: o "mudou" de uma gravação vai para todos os aparelhos daquele espaço.
pub struct Avisos {
    canais: HashMap<String, broadcast::Sender<String>>,
}

impl Avisos {
    pub fn para(espacos: &[String]) -> Avisos {
        Avisos {
            canais: espacos.iter().map(|e| (e.clone(), broadcast::channel(256).0)).collect(),
        }
    }

    pub fn avisar(&self, espaco: &str, tabelas: &[&str]) {
        if let Some(canal) = self.canais.get(espaco) {
            let _ = canal.send(json!({"ev": "mudou", "s": espaco, "t": tabelas}).to_string());
        }
    }

    /// Uma mensagem pronta (o andamento de um trabalho) para os aparelhos do espaço.
    pub fn enviar(&self, espaco: &str, texto: String) {
        if let Some(canal) = self.canais.get(espaco) {
            let _ = canal.send(texto);
        }
    }

    pub(crate) fn assinar(&self, espaco: &str) -> Option<broadcast::Receiver<String>> {
        self.canais.get(espaco).map(|c| c.subscribe())
    }
}

#[derive(Deserialize)]
struct Pedido {
    id: u64,
    s: String,
    m: String,
    #[serde(default)]
    a: Value,
}

/// O token vem no protocolo (`aupp, <token>`): o navegador não manda cabeçalho próprio num WebSocket.
fn token_de(cabecalhos: &HeaderMap) -> Option<String> {
    let valor = cabecalhos.get("Sec-WebSocket-Protocol")?.to_str().ok()?;
    let mut partes = valor.split(',').map(str::trim);
    (partes.next()? == "aupp").then(|| partes.next().map(str::to_string)).flatten().filter(|t| !t.is_empty())
}

pub async fn conectar(State(estado): State<Arc<Estado>>, cabecalhos: HeaderMap, upgrade: WebSocketUpgrade) -> Response {
    let Some(token) = token_de(&cabecalhos) else {
        return StatusCode::UNAUTHORIZED.into_response();
    };
    let Some(sessao) = estado.acesso.sessao(&token) else {
        return StatusCode::UNAUTHORIZED.into_response();
    };
    upgrade.protocols(["aupp"]).on_upgrade(move |socket| atender(socket, estado, token, sessao))
}

/// Os pedidos que não são do banco: a família, as edições na Dinzo, os trabalhos (que esperam a Dinzo) e as
/// pendências.
async fn especiais(estado: &Arc<Estado>, sessao: &Sessao, p: &Pedido) -> Option<Result<Value, crate::bancos::Erro>> {
    if let Some(r) = crate::familia::pedido(estado, sessao, &p.m, &p.a).await {
        return Some(r);
    }
    if let Some(r) = crate::livros::pedido(estado, sessao, &p.m, &p.a).await {
        return Some(r);
    }
    let grava = sessao.grava_em(&p.s);
    if !grava && (p.m.starts_with("dinzo.") && p.m != "dinzo.categorias" || p.m == "pendencias.resolver") {
        return Some(Err(crate::bancos::Erro::Negado));
    }
    if let Some(r) = crate::dinzo::editar::pedido(estado, &p.s, &p.m, &p.a).await {
        return Some(r);
    }
    if p.m.starts_with("trabalho.") {
        return crate::trabalhos::pedido(estado, &p.s, &p.m, &p.a).await;
    }
    match p.m.as_str() {
        "pendencias.listar" => Some(estado.bancos.com(&p.s, |con| crate::pendencias::listar(con))),
        "pendencias.resolver" => {
            let (chave, escolha) = (p.a["chave"].as_str().unwrap_or("").to_string(), p.a["escolha"].as_str().unwrap_or("").to_string());
            let r = estado.bancos.com(&p.s, |con| crate::pendencias::decidir(con, &chave, &escolha));
            if r.is_ok() {
                estado.avisos.avisar(&p.s, &["space_prefs"]);
                // A escolha entra já, numa sincronização rápida.
                let (estado, espaco) = (estado.clone(), p.s.clone());
                tokio::spawn(async move {
                    let _ = crate::trabalhos::sincronizar(&estado, &espaco, false, "decisão").await;
                });
            }
            Some(r.map(|_| Value::Null))
        }
        _ => None,
    }
}

/// O quadro de uma resposta: texto, ou gzip quando é grande.
fn quadro(texto: String) -> Message {
    if texto.len() <= GZIP_ACIMA {
        return Message::Text(texto.into());
    }
    let mut gz = flate2::write::GzEncoder::new(Vec::new(), flate2::Compression::fast());
    gz.write_all(texto.as_bytes()).expect("gzip na memória");
    Message::Binary(gz.finish().expect("gzip na memória").into())
}

async fn atender(socket: WebSocket, estado: Arc<Estado>, token: String, sessao: Sessao) {
    let (mut envio, mut recebe) = socket.split();
    let (tx, mut rx) = mpsc::unbounded_channel::<Message>();
    let escritor = tokio::spawn(async move {
        while let Some(m) = rx.recv().await {
            let fecha = matches!(m, Message::Close(_));
            if envio.send(m).await.is_err() || fecha {
                break;
            }
        }
    });
    let mut tarefas = Vec::new();
    for espaco in &sessao.escopos {
        let Some(mut avisos) = estado.avisos.assinar(espaco) else { continue };
        let tx = tx.clone();
        tarefas.push(tokio::spawn(async move {
            loop {
                match avisos.recv().await {
                    Ok(texto) => {
                        if tx.send(Message::Text(texto.into())).is_err() {
                            break;
                        }
                    }
                    Err(broadcast::error::RecvError::Lagged(_)) => continue,
                    Err(broadcast::error::RecvError::Closed) => break,
                }
            }
        }));
    }
    {
        let (tx, estado, token) = (tx.clone(), estado.clone(), token.clone());
        tarefas.push(tokio::spawn(async move {
            let mut relogio = tokio::time::interval(PING);
            relogio.tick().await;
            loop {
                relogio.tick().await;
                if estado.acesso.sessao(&token).is_none() {
                    let _ = tx.send(Message::Close(Some(CloseFrame {
                        code: FECHA_SESSAO,
                        reason: "sessão encerrada".into(),
                    })));
                    break;
                }
                if tx.send(Message::Ping(Default::default())).is_err() {
                    break;
                }
            }
        }));
    }
    let sessao = Arc::new(sessao);
    while let Some(Ok(msg)) = recebe.next().await {
        let texto = match msg {
            Message::Text(t) => t,
            Message::Close(_) => break,
            _ => continue,
        };
        let Ok(pedido) = serde_json::from_str::<Pedido>(&texto) else {
            tracing::warn!("Pedido ilegível do aparelho");
            continue;
        };
        let (tx, estado, sessao) = (tx.clone(), estado.clone(), sessao.clone());
        tokio::spawn(async move {
            let id = pedido.id;
            let resposta = if !sessao.escopos.contains(&pedido.s) {
                json!({"id": id, "e": {"code": "negado", "msg": "Sem acesso a este espaço"}})
            } else if let Some(r) = especiais(&estado, &sessao, &pedido).await {
                match r {
                    Ok(v) => json!({"id": id, "r": v}),
                    Err(e) => json!({"id": id, "e": {"code": e.codigo(), "msg": e.to_string()}}),
                }
            } else {
                let estado2 = estado.clone();
                let espaco = pedido.s.clone();
                let so_le = !sessao.grava_em(&espaco);
                let r = tokio::task::spawn_blocking(move || {
                    let ctx = Contexto::de(&pedido.a);
                    estado2.bancos.com(&pedido.s, |con| {
                        if !so_le {
                            return metodos::chamar(con, &pedido.m, &pedido.a, &ctx);
                        }
                        // O SQLite recusa qualquer gravação, venha de qual método vier.
                        con.pragma_update(None, "query_only", true)?;
                        let r = metodos::chamar(con, &pedido.m, &pedido.a, &ctx);
                        con.pragma_update(None, "query_only", false)?;
                        r.map_err(|e| if e.so_leitura() { crate::bancos::Erro::Negado } else { e })
                    })
                })
                .await
                .expect("pedido");
                match r {
                    Ok(r) => {
                        if !r.mudou.is_empty() {
                            estado.avisos.avisar(&espaco, &r.mudou);
                        }
                        json!({"id": id, "r": r.valor})
                    }
                    Err(e) => {
                        if e.codigo() == "banco" {
                            tracing::error!("Pedido falhou no banco: {e}");
                        }
                        json!({"id": id, "e": {"code": e.codigo(), "msg": e.to_string()}})
                    }
                }
            };
            let _ = tx.send(quadro(resposta.to_string()));
        });
    }
    for t in tarefas {
        t.abort();
    }
    drop(tx);
    let _ = escritor.await;
}

#[cfg(test)]
mod testes {
    use std::io::Read;
    use std::sync::Arc;

    use futures_util::{SinkExt, StreamExt};
    use serde_json::{Value, json};
    use tokio_tungstenite::tungstenite::Message;
    use tokio_tungstenite::tungstenite::client::IntoClientRequest;

    use crate::acesso::{PedidoLogin, sha256_hex};
    use crate::bancos::teste::banco_vazio;
    use crate::{Estado, servir};

    type Ws = tokio_tungstenite::WebSocketStream<tokio_tungstenite::MaybeTlsStream<tokio::net::TcpStream>>;

    struct Servidor {
        url: String,
        token: String,
        estado: Arc<Estado>,
        _dir: tempfile::TempDir,
    }

    async fn subir() -> Servidor {
        let dir = tempfile::tempdir().unwrap();
        banco_vazio(dir.path(), "eu");
        banco_vazio(dir.path(), "p-outro");
        let usuarios = json!({"teste": {"auth": sha256_hex("abc"), "scopes": ["eu"]}});
        std::fs::write(dir.path().join("usuarios.json"), usuarios.to_string()).unwrap();
        let estado = Arc::new(Estado::abrir(dir.path()).unwrap());
        let pedido = PedidoLogin {
            user: Some("teste".into()),
            auth: Some("abc".into()),
            device: Some("app".into()),
            password: None,
        };
        let token = estado.acesso.login(&pedido, "127.0.0.1").unwrap().token;
        let ouvinte = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let url = format!("ws://{}/v1/ws", ouvinte.local_addr().unwrap());
        tokio::spawn(servir(ouvinte, estado.clone()));
        Servidor { url, token, estado, _dir: dir }
    }

    /// Dois usuários que dividem `p-outro`: `teste` (também com `eu`) e `outra` (com nome no arquivo).
    struct Familia {
        url: String,
        teste: String,
        outra: String,
        _dir: tempfile::TempDir,
    }

    async fn subir_familia() -> Familia {
        let dir = tempfile::tempdir().unwrap();
        banco_vazio(dir.path(), "eu");
        banco_vazio(dir.path(), "p-outro");
        let usuarios = json!({"teste": {"auth": sha256_hex("abc"), "scopes": ["eu", "p-outro"]},
                              "outra": {"auth": sha256_hex("xyz"), "scopes": ["p-outro"], "nome": "Outra"}});
        std::fs::write(dir.path().join("usuarios.json"), usuarios.to_string()).unwrap();
        let estado = Arc::new(Estado::abrir(dir.path()).unwrap());
        let entrar = |user: &str, auth: &str| {
            let pedido = PedidoLogin {
                user: Some(user.into()),
                auth: Some(auth.into()),
                device: Some("app".into()),
                password: None,
            };
            estado.acesso.login(&pedido, "127.0.0.1").unwrap().token
        };
        let (teste, outra) = (entrar("teste", "abc"), entrar("outra", "xyz"));
        let ouvinte = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let url = format!("ws://{}/v1/ws", ouvinte.local_addr().unwrap());
        tokio::spawn(servir(ouvinte, estado));
        Familia { url, teste, outra, _dir: dir }
    }

    /// A resposta do pedido [id] (pula os avisos).
    async fn resposta(ws: &mut Ws, id: u64) -> Value {
        esperar(ws, |v| v["id"] == id).await
    }

    async fn conectar(url: &str, token: &str) -> Result<Ws, tokio_tungstenite::tungstenite::Error> {
        let mut pedido = url.into_client_request().unwrap();
        pedido.headers_mut().insert("Sec-WebSocket-Protocol", format!("aupp, {token}").parse().unwrap());
        tokio_tungstenite::connect_async(pedido).await.map(|(ws, _)| ws)
    }

    async fn pedir(ws: &mut Ws, id: u64, s: &str, m: &str, a: Value) {
        ws.send(Message::text(json!({"id": id, "s": s, "m": m, "a": a}).to_string())).await.unwrap();
    }

    /// A próxima mensagem que satisfaz [quer], em texto ou em gzip.
    async fn esperar(ws: &mut Ws, quer: impl Fn(&Value) -> bool) -> Value {
        loop {
            let msg = tokio::time::timeout(std::time::Duration::from_secs(5), ws.next()).await.expect("demorou").unwrap().unwrap();
            let v: Value = match msg {
                Message::Text(t) => serde_json::from_str(&t).unwrap(),
                Message::Binary(b) => {
                    let mut texto = String::new();
                    flate2::read::GzDecoder::new(&b[..]).read_to_string(&mut texto).unwrap();
                    serde_json::from_str(&texto).unwrap()
                }
                _ => continue,
            };
            if quer(&v) {
                return v;
            }
        }
    }

    /// O app web mora em outro endereço: o navegador pergunta antes (OPTIONS) e só lê a resposta com a permissão.
    #[tokio::test]
    async fn o_app_web_pode_pedir_de_outro_endereco() {
        let s = subir().await;
        let base = s.url.replace("ws://", "http://").replace("/v1/ws", "");
        let cliente = reqwest::Client::new();
        let antes = cliente
            .request(reqwest::Method::OPTIONS, format!("{base}/v1/login"))
            .header("Origin", "https://app.exemplo")
            .header("Access-Control-Request-Method", "POST")
            .header("Access-Control-Request-Headers", "content-type")
            .send()
            .await
            .unwrap();
        assert!(antes.status().is_success());
        assert_eq!(antes.headers()["access-control-allow-origin"], "*");
        let saude = cliente.get(format!("{base}/v1/health")).header("Origin", "https://app.exemplo").send().await.unwrap();
        assert_eq!(saude.headers()["access-control-allow-origin"], "*");
    }

    #[tokio::test]
    async fn no_espaco_de_outra_pessoa_so_le() {
        let f = subir_familia().await;
        let mut eu = conectar(&f.url, &f.teste).await.unwrap();
        let mut ela = conectar(&f.url, &f.outra).await.unwrap();
        pedir(&mut eu, 1, "p-outro", "teste.gravar", json!({"key": "k", "value": "v"})).await;
        assert_eq!(resposta(&mut eu, 1).await["e"]["code"], "negado");
        pedir(&mut eu, 2, "p-outro", "sql.executar", json!({"sql": "DELETE FROM space_prefs", "args": []})).await;
        assert_eq!(resposta(&mut eu, 2).await["e"]["code"], "negado");
        pedir(&mut eu, 3, "p-outro", "dinzo.renomear", json!({"id": "tx", "titulo": "x"})).await;
        assert_eq!(resposta(&mut eu, 3).await["e"]["code"], "negado");
        pedir(&mut eu, 6, "p-outro", "dinzo.assinatura", json!({"id": "s1", "nome": "x"})).await;
        assert_eq!(resposta(&mut eu, 6).await["e"]["code"], "negado");
        // Ler pode, e no próprio grava.
        pedir(&mut eu, 4, "p-outro", "sql.consultar", json!({"sql": "SELECT count(*) AS n FROM space_prefs", "args": []})).await;
        assert!(resposta(&mut eu, 4).await["e"].is_null());
        pedir(&mut eu, 5, "eu", "teste.gravar", json!({"key": "k", "value": "v"})).await;
        assert!(resposta(&mut eu, 5).await["e"].is_null());
        pedir(&mut ela, 1, "p-outro", "teste.gravar", json!({"key": "k", "value": "v"})).await;
        assert!(resposta(&mut ela, 1).await["e"].is_null());
    }

    #[tokio::test]
    async fn editar_na_dinzo_so_transacao_do_espaco() {
        let f = subir_familia().await;
        let mut ela = conectar(&f.url, &f.outra).await.unwrap();
        pedir(&mut ela, 1, "p-outro", "dinzo.renomear", json!({"id": "tx-de-outro", "titulo": "Mercado"})).await;
        assert_eq!(resposta(&mut ela, 1).await["e"]["code"], "negado");
    }

    #[tokio::test]
    async fn familia_pessoas_mostra_a_outra_pessoa() {
        let f = subir_familia().await;
        let mut ws = conectar(&f.url, &f.teste).await.unwrap();
        pedir(&mut ws, 1, "eu", "familia.pessoas", json!({})).await;
        let r = resposta(&mut ws, 1).await;
        assert_eq!((&r["r"]["eu"], &r["r"]["nome"]), (&json!("teste"), &json!("Teste")));
        assert_eq!(r["r"]["outros"][0]["usuario"], "outra");
        assert_eq!(r["r"]["outros"][0]["nome"], "Outra");
    }

    #[tokio::test]
    async fn caixinha_vinculada_mostra_a_outra_e_o_total() {
        let f = subir_familia().await;
        let mut eu = conectar(&f.url, &f.teste).await.unwrap();
        let mut ela = conectar(&f.url, &f.outra).await.unwrap();
        let caixinha = |nome: &str, inicial: f64| {
            json!({"wallet": {"name": nome, "color": null, "icon": 1, "icon_emoji": null, "initial_amount": inicial, "is_archived": 0,
                   "is_default": 0, "is_predefined": 0, "sort_order": 0, "kind": "normal", "person": null}})
        };
        pedir(&mut eu, 1, "eu", "addWallet", caixinha("Viagem", 1500.0)).await;
        let minha = resposta(&mut eu, 1).await["r"].as_i64().unwrap();
        pedir(&mut ela, 2, "p-outro", "addWallet", caixinha("Viagem dela", 800.0)).await;
        let dela = resposta(&mut ela, 2).await["r"].as_i64().unwrap();

        // Sem marcar, ela não vê a minha para vincular.
        pedir(&mut ela, 3, "p-outro", "caixinhas.disponiveis", json!({"espaco": "p-outro"})).await;
        assert_eq!(resposta(&mut ela, 3).await["r"], json!([]));
        // Ela não marca caixinha no meu espaço.
        pedir(&mut ela, 4, "p-outro", "caixinhas.vinculavel", json!({"espaco": "eu", "id": minha, "sim": true})).await;
        assert_eq!(resposta(&mut ela, 4).await["e"]["code"], "negado");
        pedir(&mut eu, 5, "eu", "caixinhas.vinculavel", json!({"espaco": "eu", "id": minha, "sim": true})).await;
        resposta(&mut eu, 5).await;
        pedir(&mut ela, 6, "p-outro", "caixinhas.disponiveis", json!({"espaco": "p-outro"})).await;
        let d = resposta(&mut ela, 6).await["r"].clone();
        assert_eq!((&d[0]["nome"], &d[0]["espaco"], &d[0]["pessoa"]["usuario"]), (&json!("Viagem"), &json!("eu"), &json!("teste")));

        pedir(&mut ela, 7, "p-outro", "caixinhas.vincular", json!({"espaco": "p-outro", "id": dela, "outra_espaco": "eu", "outra_id": minha})).await;
        assert_eq!(resposta(&mut ela, 7).await["e"], Value::Null);
        pedir(&mut eu, 8, "eu", "caixinhas.listar", json!({"espaco": "eu"})).await;
        let l = resposta(&mut eu, 8).await["r"].clone();
        assert_eq!(l["vinculaveis"], json!([minha]));
        assert_eq!(l["vinculos"][0]["outra"]["saldo"], 800.0);
        assert_eq!(l["vinculos"][0]["outra"]["pessoa"]["nome"], "Outra");
        assert_eq!(l["vinculos"][0]["total"], 2300.0);
        // Ela vê o mesmo do lado dela.
        pedir(&mut ela, 9, "p-outro", "caixinhas.listar", json!({"espaco": "p-outro"})).await;
        assert_eq!(resposta(&mut ela, 9).await["r"]["vinculos"][0]["outra"]["saldo"], 1500.0);
        // Vinculada, não desmarca mais; ela não lê o meu espaço.
        pedir(&mut eu, 10, "eu", "caixinhas.vinculavel", json!({"espaco": "eu", "id": minha, "sim": false})).await;
        assert_eq!(resposta(&mut eu, 10).await["e"]["code"], "negado");
        pedir(&mut ela, 11, "p-outro", "caixinhas.listar", json!({"espaco": "eu"})).await;
        assert_eq!(resposta(&mut ela, 11).await["e"]["code"], "negado");
    }

    #[tokio::test]
    async fn a_outra_pessoa_ve_a_compra_na_hora() {
        let f = subir_familia().await;
        let mut eu = conectar(&f.url, &f.teste).await.unwrap();
        let mut ela = conectar(&f.url, &f.outra).await.unwrap();
        pedir(&mut eu, 1, "eu", "compras.adicionar", json!({"nome": "Arroz"})).await;
        resposta(&mut eu, 1).await;
        let aviso = esperar(&mut ela, |v| v["ev"] == "mudou").await;
        assert_eq!(aviso, json!({"ev": "mudou", "s": "p-outro", "t": ["familia"]}));
        pedir(&mut ela, 2, "p-outro", "compras.listar", json!({})).await;
        let r = resposta(&mut ela, 2).await;
        assert_eq!(r["r"]["itens"][0]["nome"], "Arroz");
        assert_eq!(r["r"]["itens"][0]["por"], "teste");
    }

    #[tokio::test]
    async fn duas_pessoas_ao_mesmo_tempo_nao_perdem_itens() {
        let f = subir_familia().await;
        let mut eu = conectar(&f.url, &f.teste).await.unwrap();
        let mut ela = conectar(&f.url, &f.outra).await.unwrap();
        for i in 0..10u64 {
            pedir(&mut eu, i, "eu", "compras.adicionar", json!({"nome": format!("eu {i}")})).await;
            pedir(&mut ela, i, "p-outro", "compras.adicionar", json!({"nome": format!("ela {i}")})).await;
        }
        // As respostas vêm fora de ordem: só contar as 10 de cada um.
        for ws in [&mut eu, &mut ela] {
            for _ in 0..10 {
                let r = esperar(ws, |v| v.get("id").is_some()).await;
                assert!(r.get("r").is_some(), "{r}");
            }
        }
        pedir(&mut eu, 99, "eu", "compras.listar", json!({})).await;
        let r = resposta(&mut eu, 99).await;
        assert_eq!(r["r"]["itens"].as_array().unwrap().len(), 20);
    }

    #[tokio::test]
    async fn pedido_ping_responde_pong() {
        let s = subir().await;
        let mut ws = conectar(&s.url, &s.token).await.unwrap();
        pedir(&mut ws, 1, "eu", "ping", json!({})).await;
        assert_eq!(esperar(&mut ws, |v| v["id"] == 1).await["r"], "pong");
    }

    #[tokio::test]
    async fn espaco_fora_do_escopo_e_negado() {
        let s = subir().await;
        let mut ws = conectar(&s.url, &s.token).await.unwrap();
        pedir(&mut ws, 1, "p-outro", "ping", json!({})).await;
        assert_eq!(esperar(&mut ws, |v| v["id"] == 1).await["e"]["code"], "negado");
    }

    #[tokio::test]
    async fn gravacao_manda_mudou_para_os_dois_aparelhos() {
        let s = subir().await;
        let mut a = conectar(&s.url, &s.token).await.unwrap();
        let mut b = conectar(&s.url, &s.token).await.unwrap();
        pedir(&mut b, 9, "eu", "ping", json!({})).await;
        esperar(&mut b, |v| v["id"] == 9).await;
        pedir(&mut a, 1, "eu", "teste.gravar", json!({"key": "k", "value": "v"})).await;
        for ws in [&mut a, &mut b] {
            let aviso = esperar(ws, |v| v["ev"] == "mudou").await;
            assert_eq!(aviso, json!({"ev": "mudou", "s": "eu", "t": ["space_prefs"]}));
        }
    }

    #[tokio::test]
    async fn duas_gravacoes_ao_mesmo_tempo_entram_as_duas() {
        let s = subir().await;
        let mut a = conectar(&s.url, &s.token).await.unwrap();
        let mut b = conectar(&s.url, &s.token).await.unwrap();
        for i in 0..10u64 {
            pedir(&mut a, i, "eu", "teste.gravar", json!({"key": format!("a{i}"), "value": "x"})).await;
            pedir(&mut b, i, "eu", "teste.gravar", json!({"key": format!("b{i}"), "value": "x"})).await;
        }
        for ws in [&mut a, &mut b] {
            // As respostas chegam em qualquer ordem.
            let mut vistas = std::collections::BTreeSet::new();
            while vistas.len() < 10 {
                let v = esperar(ws, |v| v.get("id").is_some()).await;
                assert!(v.get("e").is_none(), "{v}");
                vistas.insert(v["id"].as_u64().unwrap());
            }
        }
        let n: i64 = s
            .estado
            .bancos
            .com("eu", |c| Ok(c.query_row("SELECT count(*) FROM space_prefs WHERE key GLOB '[ab][0-9]'", [], |r| r.get(0))?))
            .unwrap();
        assert_eq!(n, 20);
    }

    #[tokio::test]
    async fn resposta_grande_vem_em_gzip() {
        let s = subir().await;
        let mut ws = conectar(&s.url, &s.token).await.unwrap();
        pedir(&mut ws, 1, "eu", "teste.grande", json!({})).await;
        let msg = tokio::time::timeout(std::time::Duration::from_secs(5), ws.next()).await.unwrap().unwrap().unwrap();
        let Message::Binary(b) = msg else { panic!("esperava binário, veio {msg:?}") };
        let mut texto = String::new();
        flate2::read::GzDecoder::new(&b[..]).read_to_string(&mut texto).unwrap();
        let v: Value = serde_json::from_str(&texto).unwrap();
        assert_eq!(v["r"].as_str().unwrap().len(), 20 * 1024);
    }

    #[tokio::test]
    async fn token_invalido_nao_conecta() {
        let s = subir().await;
        let erro = conectar(&s.url, "errado").await.err().unwrap().to_string();
        assert!(erro.contains("401"), "{erro}");
    }

    #[tokio::test]
    async fn senha_trocada_fecha_com_4401() {
        let s = subir().await;
        let mut ws = conectar(&s.url, &s.token).await.unwrap();
        let outra = json!({"teste": {"auth": sha256_hex("outra"), "scopes": ["eu"]}});
        tokio::time::sleep(std::time::Duration::from_millis(20)).await;
        std::fs::write(s._dir.path().join("usuarios.json"), outra.to_string()).unwrap();
        loop {
            let msg = tokio::time::timeout(std::time::Duration::from_secs(5), ws.next()).await.expect("demorou").unwrap().unwrap();
            if let Message::Close(Some(f)) = msg {
                assert_eq!(u16::from(f.code), 4401);
                break;
            }
        }
    }
}
