//! O cliente do crosspoint-sync (`AUPP_CROSSPOINT`, padrão `http://localhost:8084/sync`): só `GET` em
//! `/api/v1/...`, com a conta do sync da pessoa (`crosspoint/<usuário>.txt` nos segredos, `usuario:senha`).

use std::collections::HashMap;
use std::path::Path;
pub use std::time::Duration;
use std::time::Instant;

use md5::{Digest, Md5};
use parking_lot::Mutex;
use serde_json::Value;

/// Quanto tempo uma resposta do crosspoint vale.
const VALIDADE: Duration = Duration::from_secs(60);

/// A conta do sync: o usuário e a chave do KOSync (o MD5 da senha).
#[derive(Clone, Debug)]
pub struct Conta {
    pub usuario: String,
    pub chave: String,
}

/// A conta do sync de [usuario] do AUPP, de `crosspoint/<usuario>.txt` em [pasta].
pub fn conta_em(pasta: &Path, usuario: &str) -> Option<Conta> {
    if usuario.is_empty() || usuario.contains(['/', '\\', '.']) {
        return None;
    }
    let texto = std::fs::read_to_string(pasta.join("crosspoint").join(format!("{usuario}.txt"))).ok()?;
    let (nome, senha) = texto.trim().split_once(':')?;
    if nome.is_empty() || senha.is_empty() {
        return None;
    }
    let chave = Md5::digest(senha.as_bytes()).iter().map(|b| format!("{b:02x}")).collect();
    Some(Conta { usuario: nome.to_string(), chave })
}

/// A conta do sync de [usuario] do AUPP, da pasta dos segredos.
pub fn conta_de(usuario: &str) -> Option<Conta> {
    conta_em(&crate::segredos::pasta(), usuario)
}

/// Por que não veio resposta.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Falha {
    /// A pessoa não tem conta do sync nos segredos.
    SemConta,
    /// O crosspoint não respondeu, demorou ou respondeu erro.
    ForaDoAr,
}

pub struct Cliente {
    base: String,
    http: reqwest::Client,
}

impl Cliente {
    /// O de `AUPP_CROSSPOINT`, padrão `http://localhost:8084/sync`.
    pub fn novo() -> Cliente {
        let base = std::env::var("AUPP_CROSSPOINT").unwrap_or_else(|_| "http://localhost:8084/sync".into());
        Cliente::com_base(&base)
    }

    pub fn com_base(base: &str) -> Cliente {
        let http = reqwest::Client::builder().timeout(Duration::from_secs(5)).build().expect("cliente HTTP");
        Cliente { base: base.trim_end_matches('/').to_string(), http }
    }

    /// `GET {base}/api/v1/{caminho}` com a conta, em até [tempo].
    pub async fn pegar(&self, conta: &Conta, caminho: &str, tempo: Duration) -> Result<Value, Falha> {
        match self.bytes(conta, caminho, tempo).await {
            Ok((_, b)) => serde_json::from_slice(&b).map_err(|_| Falha::ForaDoAr),
            // Aqui SemConta é 404: para quem pede uma tela, o crosspoint não deu o que devia.
            Err(_) => Err(Falha::ForaDoAr),
        }
    }

    /// `{metodo} {base}/api/v1/{caminho}` com [corpo] em JSON: as edições, como o painel manda.
    pub async fn enviar(&self, conta: &Conta, metodo: reqwest::Method, caminho: &str, corpo: Option<&Value>, tempo: Duration) -> Result<Value, Falha> {
        let mut pedido = self
            .http
            .request(metodo, format!("{}/api/v1/{}", self.base, caminho))
            .header("x-auth-user", &conta.usuario)
            .header("x-auth-key", &conta.chave)
            .timeout(tempo);
        if let Some(c) = corpo {
            pedido = pedido.json(c);
        }
        let resposta = pedido.send().await.map_err(|_| Falha::ForaDoAr)?;
        if !resposta.status().is_success() {
            tracing::warn!("crosspoint: {} ao mudar {}", resposta.status(), caminho.split('?').next().unwrap_or(""));
            return Err(Falha::ForaDoAr);
        }
        let b = resposta.bytes().await.map_err(|_| Falha::ForaDoAr)?;
        Ok(serde_json::from_slice(&b).unwrap_or(Value::Null))
    }

    /// Os bytes e o tipo de `GET {base}/api/v1/{caminho}` (as capas); `Ok(None)` quando não existe (404).
    pub async fn arquivo(&self, conta: &Conta, caminho: &str, tempo: Duration) -> Result<Option<(String, Vec<u8>)>, Falha> {
        match self.bytes(conta, caminho, tempo).await {
            Ok(r) => Ok(Some(r)),
            Err(Falha::SemConta) => Ok(None),
            Err(f) => Err(f),
        }
    }

    /// `SemConta` aqui quer dizer 404.
    async fn bytes(&self, conta: &Conta, caminho: &str, tempo: Duration) -> Result<(String, Vec<u8>), Falha> {
        let pedido = self
            .http
            .get(format!("{}/api/v1/{}", self.base, caminho))
            .header("x-auth-user", &conta.usuario)
            .header("x-auth-key", &conta.chave)
            .timeout(tempo)
            .send();
        let resposta = pedido.await.map_err(|_| Falha::ForaDoAr)?;
        if resposta.status() == reqwest::StatusCode::NOT_FOUND {
            return Err(Falha::SemConta);
        }
        if !resposta.status().is_success() {
            tracing::warn!("crosspoint: {} em {}", resposta.status(), caminho.split('?').next().unwrap_or(""));
            return Err(Falha::ForaDoAr);
        }
        let tipo = resposta.headers().get("content-type").and_then(|v| v.to_str().ok()).unwrap_or("").to_string();
        let b = resposta.bytes().await.map_err(|_| Falha::ForaDoAr)?;
        Ok((tipo, b.to_vec()))
    }
}

type Contas = Box<dyn Fn(&str) -> Option<Conta> + Send + Sync>;

/// O cliente com as contas e as respostas dos últimos 60 s de cada pessoa.
pub struct Livros {
    pub cliente: Cliente,
    contas: Contas,
    cache: Mutex<HashMap<(String, String), (Instant, Value)>>,
    /// Onde as capas ficam guardadas (`<dados>/capas/<usuário>/<doc>`).
    pub capas: std::path::PathBuf,
}

impl Livros {
    pub fn novo(dados: &Path) -> Livros {
        Livros::com(Cliente::novo(), conta_de).com_capas(dados.join("capas"))
    }

    pub fn com(cliente: Cliente, contas: impl Fn(&str) -> Option<Conta> + Send + Sync + 'static) -> Livros {
        let capas = std::env::temp_dir().join("aupp-capas");
        Livros {
            cliente,
            contas: Box::new(contas),
            cache: Mutex::new(HashMap::new()),
            capas,
        }
    }

    pub fn com_capas(mut self, pasta: std::path::PathBuf) -> Livros {
        self.capas = pasta;
        self
    }

    pub fn conta(&self, usuario_aupp: &str) -> Option<Conta> {
        (self.contas)(usuario_aupp)
    }

    /// [caminho] da conta do sync de [usuario_aupp], da memória se pedido há menos de 60 s.
    pub async fn pegar(&self, usuario_aupp: &str, caminho: &str, tempo: Duration) -> Result<Value, Falha> {
        let conta = self.conta(usuario_aupp).ok_or(Falha::SemConta)?;
        let chave = (usuario_aupp.to_string(), caminho.to_string());
        if let Some((quando, v)) = self.cache.lock().get(&chave)
            && quando.elapsed() < VALIDADE
        {
            return Ok(v.clone());
        }
        let v = self.cliente.pegar(&conta, caminho, tempo).await?;
        let mut cache = self.cache.lock();
        cache.retain(|_, (quando, _)| quando.elapsed() < VALIDADE);
        cache.insert(chave, (Instant::now(), v.clone()));
        Ok(v)
    }

    /// O texto de [caminho] (o export das sessões, em linhas JSON), da memória se pedido há menos de 60 s.
    pub async fn pegar_texto(&self, usuario_aupp: &str, caminho: &str, tempo: Duration) -> Result<String, Falha> {
        let conta = self.conta(usuario_aupp).ok_or(Falha::SemConta)?;
        let chave = (usuario_aupp.to_string(), format!("texto:{caminho}"));
        if let Some((quando, Value::String(t))) = self.cache.lock().get(&chave)
            && quando.elapsed() < VALIDADE
        {
            return Ok(t.clone());
        }
        let (_, bytes) = self.cliente.bytes(&conta, caminho, tempo).await.map_err(|_| Falha::ForaDoAr)?;
        let texto = String::from_utf8_lossy(&bytes).into_owned();
        let mut cache = self.cache.lock();
        cache.retain(|_, (quando, _)| quando.elapsed() < VALIDADE);
        cache.insert(chave, (Instant::now(), Value::String(texto.clone())));
        Ok(texto)
    }

    /// [caminho] da conta de [usuario_aupp], sem passar pela memória.
    pub async fn pegar_agora(&self, usuario_aupp: &str, caminho: &str, tempo: Duration) -> Result<Value, Falha> {
        let conta = self.conta(usuario_aupp).ok_or(Falha::SemConta)?;
        self.cliente.pegar(&conta, caminho, tempo).await
    }

    /// Uma edição na conta de [usuario_aupp]; depois dela, as telas da pessoa pedem tudo de novo.
    pub async fn mudar(&self, usuario_aupp: &str, metodo: reqwest::Method, caminho: &str, corpo: Option<&Value>, tempo: Duration) -> Result<Value, Falha> {
        let conta = self.conta(usuario_aupp).ok_or(Falha::SemConta)?;
        let r = self.cliente.enviar(&conta, metodo, caminho, corpo, tempo).await;
        self.cache.lock().retain(|(u, _), _| u != usuario_aupp);
        r
    }
}

#[cfg(test)]
mod testes {
    use super::*;
    use axum::http::{HeaderMap, StatusCode};
    use std::sync::Arc;
    use std::sync::atomic::{AtomicUsize, Ordering};

    fn md5(texto: &str) -> String {
        use md5::{Digest, Md5};
        Md5::digest(texto.as_bytes()).iter().map(|b| format!("{b:02x}")).collect()
    }

    #[test]
    fn conta_le_usuario_e_md5_da_senha() {
        let dir = tempfile::tempdir().unwrap();
        std::fs::create_dir(dir.path().join("crosspoint")).unwrap();
        std::fs::write(dir.path().join("crosspoint/ana.txt"), "ana-sync:segredo:com:dois-pontos\n").unwrap();
        let conta = conta_em(dir.path(), "ana").unwrap();
        assert_eq!(conta.usuario, "ana-sync");
        assert_eq!(conta.chave, md5("segredo:com:dois-pontos"));
    }

    #[test]
    fn sem_segredo_nao_ha_conta() {
        let dir = tempfile::tempdir().unwrap();
        assert!(conta_em(dir.path(), "bia").is_none());
        std::fs::create_dir(dir.path().join("crosspoint")).unwrap();
        std::fs::write(dir.path().join("crosspoint/bia.txt"), "sem-senha").unwrap();
        assert!(conta_em(dir.path(), "bia").is_none());
    }

    /// Um crosspoint falso: confere os cabeçalhos da conta `ana-sync`/`chave`, conta as chamadas e responde
    /// `{"caminho": ...}`; `/api/v1/proibido` responde 401.
    async fn crosspoint_falso() -> (String, Arc<AtomicUsize>) {
        let chamadas = Arc::new(AtomicUsize::new(0));
        let c = chamadas.clone();
        let app = axum::Router::new().route(
            "/sync/api/v1/{*resto}",
            axum::routing::get(move |axum::extract::Path(resto): axum::extract::Path<String>, cab: HeaderMap| {
                let c = c.clone();
                async move {
                    c.fetch_add(1, Ordering::SeqCst);
                    let certo = cab.get("x-auth-user").is_some_and(|v| v == "ana-sync") && cab.get("x-auth-key").is_some_and(|v| v == "chave");
                    if !certo || resto == "proibido" {
                        return (StatusCode::UNAUTHORIZED, axum::Json(serde_json::json!({"code": 2001})));
                    }
                    (StatusCode::OK, axum::Json(serde_json::json!({"caminho": resto})))
                }
            }),
        );
        let ouvinte = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let porta = ouvinte.local_addr().unwrap().port();
        tokio::spawn(async move { axum::serve(ouvinte, app).await.unwrap() });
        (format!("http://127.0.0.1:{porta}/sync"), chamadas)
    }

    fn ana() -> Conta {
        Conta { usuario: "ana-sync".into(), chave: "chave".into() }
    }

    #[tokio::test]
    async fn pegar_manda_os_cabecalhos() {
        let (base, _) = crosspoint_falso().await;
        let v = Cliente::com_base(&base).pegar(&ana(), "stats/overview?tz=180", Duration::from_secs(2)).await.unwrap();
        assert_eq!(v["caminho"], "stats/overview");
    }

    #[tokio::test]
    async fn erro_ou_servidor_parado_e_fora_do_ar() {
        let (base, _) = crosspoint_falso().await;
        let cliente = Cliente::com_base(&base);
        assert!(matches!(cliente.pegar(&ana(), "proibido", Duration::from_secs(2)).await, Err(Falha::ForaDoAr)));
        let parado = {
            let l = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
            l.local_addr().unwrap().port()
        };
        let cliente = Cliente::com_base(&format!("http://127.0.0.1:{parado}/sync"));
        assert!(matches!(cliente.pegar(&ana(), "progress", Duration::from_secs(2)).await, Err(Falha::ForaDoAr)));
    }

    #[tokio::test]
    async fn texto_vem_cru_e_fica_na_memoria() {
        let (base, chamadas) = crosspoint_falso().await;
        let livros = Livros::com(Cliente::com_base(&base), |u| (u == "ana").then(ana));
        for _ in 0..2 {
            let t = livros.pegar_texto("ana", "stats/sessions/export?tz=180", Duration::from_secs(2)).await.unwrap();
            assert_eq!(t, r#"{"caminho":"stats/sessions/export"}"#);
        }
        assert_eq!(chamadas.load(Ordering::SeqCst), 1);
        // O mesmo caminho como JSON não reaproveita o texto, nem o contrário.
        livros.pegar("ana", "stats/sessions/export?tz=180", Duration::from_secs(2)).await.unwrap();
        assert_eq!(chamadas.load(Ordering::SeqCst), 2);
    }

    #[tokio::test]
    async fn cache_devolve_sem_chamar_de_novo_por_60s() {
        let (base, chamadas) = crosspoint_falso().await;
        let livros = Livros::com(Cliente::com_base(&base), |u| (u == "ana").then(ana));
        for _ in 0..3 {
            livros.pegar("ana", "progress", Duration::from_secs(2)).await.unwrap();
        }
        assert_eq!(chamadas.load(Ordering::SeqCst), 1);
        livros.pegar("ana", "clippings", Duration::from_secs(2)).await.unwrap();
        assert_eq!(chamadas.load(Ordering::SeqCst), 2);
        assert!(matches!(livros.pegar("bia", "progress", Duration::from_secs(2)).await, Err(Falha::SemConta)));
    }
}
