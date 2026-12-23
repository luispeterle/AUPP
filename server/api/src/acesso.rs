//! Login e sessões: os mesmos usuários do Worker (`usuarios.json`), as sessões em `servidor.db`.

use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use base64::Engine;
use parking_lot::Mutex;
use rusqlite::{Connection, OptionalExtension, params};
use serde::{Deserialize, Serialize};
use serde_json::Value;
use sha2::{Digest, Sha256};

const DIA_MS: i64 = 24 * 60 * 60 * 1000;
const FALHAS_MAX: usize = 5;
const FALHAS_JANELA: Duration = Duration::from_secs(15 * 60);

pub fn sha256_hex(texto: &str) -> String {
    Sha256::digest(texto.as_bytes()).iter().map(|b| format!("{b:02x}")).collect()
}

/// Igual em tempo constante para tamanhos iguais.
fn mesmo_texto(a: &str, b: &str) -> bool {
    let (x, y) = (a.as_bytes(), b.as_bytes());
    x.len() == y.len() && x.iter().zip(y).fold(0u8, |acc, (p, q)| acc | (p ^ q)) == 0
}

/// O custo do hash guardado em `usuarios.json`: Argon2id com 64 MiB, 3 passadas e 4 faixas (RFC 9106, a segunda
/// recomendação). `LoginKeys.servidor` (`login-crypto.dart`) faz o mesmo.
const MEMORIA_KIB: u32 = 64 * 1024;
const PASSADAS: u32 = 3;
const FAIXAS: u32 = 4;

fn argon2id() -> argon2::Argon2<'static> {
    let params = argon2::Params::new(MEMORIA_KIB, PASSADAS, FAIXAS, Some(32)).expect("parâmetros do Argon2");
    argon2::Argon2::new(argon2::Algorithm::Argon2id, argon2::Version::V0x13, params)
}

/// O hash da senha para `usuarios.json`: Argon2id em PHC (`$argon2id$v=19$m=65536,t=3,p=4$<sal>$<hash>`), sal
/// aleatório de 16 bytes. `aupp-api --hash-senha` imprime um, com a senha da entrada padrão.
pub fn hash_da_senha(senha: &str) -> String {
    use argon2::PasswordHasher;
    argon2id().hash_password(senha.as_bytes()).expect("Argon2id").to_string()
}

/// Se [senha] é a do [guardado] (PHC); os parâmetros vêm do próprio hash.
fn confere(guardado: &str, senha: &str) -> bool {
    use argon2::PasswordVerifier;
    argon2id().verify_password(senha.as_bytes(), guardado).is_ok()
}

/// Um hash qualquer, para o usuário que não existe custar o mesmo que a senha errada.
fn hash_de_ninguem() -> &'static str {
    static H: std::sync::OnceLock<String> = std::sync::OnceLock::new();
    H.get_or_init(|| hash_da_senha("ninguém tem esta senha"))
}

fn agora_ms() -> i64 {
    SystemTime::now().duration_since(UNIX_EPOCH).unwrap().as_millis() as i64
}

/// O começo do SHA-256 do hash da senha (o PHC começa igual para todos): trocar a senha derruba as sessões.
fn marca(entrada: &Value) -> String {
    match entrada["auth"].as_str().unwrap_or("") {
        "" => String::new(),
        auth => sha256_hex(auth)[..16].to_string(),
    }
}

fn escopos_de(entrada: &Value) -> Vec<String> {
    entrada["scopes"]
        .as_array()
        .map(|l| l.iter().filter_map(|s| s.as_str().map(str::to_string)).collect())
        .unwrap_or_default()
}

#[derive(Deserialize)]
pub struct PedidoLogin {
    pub user: Option<String>,
    pub device: Option<String>,
    /// A senha, conferida com o hash de `usuarios.json` ([confere]).
    pub password: Option<String>,
}

#[derive(Serialize, Debug)]
pub struct RespostaLogin {
    pub token: String,
    pub scopes: Vec<String>,
    pub expires: i64,
}

#[derive(Debug)]
pub enum FalhaLogin {
    Negado,
    Devagar,
}

#[derive(Debug, Clone)]
pub struct Sessao {
    pub usuario: String,
    pub escopos: Vec<String>,
}

impl Sessao {
    /// Grava só no próprio espaço (o primeiro dos seus) e no `global`: o de outra pessoa ela só vê.
    pub fn grava_em(&self, espaco: &str) -> bool {
        espaco == crate::global::GLOBAL || self.escopos.iter().find(|e| *e != crate::global::GLOBAL && *e != "dinzo").is_some_and(|e| e == espaco)
    }
}

pub struct Acesso {
    arquivo: PathBuf,
    usuarios: Mutex<(Option<SystemTime>, serde_json::Map<String, Value>)>,
    servidor: Mutex<Connection>,
    falhas: Mutex<HashMap<String, Vec<Instant>>>,
}

impl Acesso {
    pub fn abrir(dados: &Path) -> anyhow::Result<Acesso> {
        std::fs::create_dir_all(dados)?;
        let servidor = Connection::open(dados.join("servidor.db"))?;
        servidor.pragma_update(None, "journal_mode", "WAL")?;
        servidor.execute_batch(
            "CREATE TABLE IF NOT EXISTS sessoes (hash TEXT PRIMARY KEY, usuario TEXT NOT NULL, escopos TEXT NOT NULL, \
             validade INTEGER NOT NULL, marca TEXT NOT NULL)",
        )?;
        Ok(Acesso {
            arquivo: dados.join("usuarios.json"),
            usuarios: Mutex::new((None, serde_json::Map::new())),
            servidor: Mutex::new(servidor),
            falhas: Mutex::new(HashMap::new()),
        })
    }

    /// Os usuários como estão no arquivo agora (relido quando ele muda).
    pub(crate) fn usuarios(&self) -> serde_json::Map<String, Value> {
        let mut atual = self.usuarios.lock();
        let quando = std::fs::metadata(&self.arquivo).and_then(|m| m.modified()).ok();
        if quando != atual.0 {
            let lido = std::fs::read_to_string(&self.arquivo).ok().and_then(|t| serde_json::from_str(&t).ok());
            *atual = (quando, lido.unwrap_or_default());
        }
        atual.1.clone()
    }

    /// O que a senha deriva (nunca a senha) contra o hash guardado; a mesma resposta para senha errada e
    /// usuário que não existe.
    pub fn login(&self, pedido: &PedidoLogin, ip: &str) -> Result<RespostaLogin, FalhaLogin> {
        let mut falhas = self.falhas.lock();
        let lista = falhas.entry(ip.to_string()).or_default();
        lista.retain(|t| t.elapsed() < FALHAS_JANELA);
        if lista.len() >= FALHAS_MAX {
            return Err(FalhaLogin::Devagar);
        }
        let usuario = pedido.user.as_deref().unwrap_or("").trim().to_lowercase();
        let senha = pedido.password.as_deref().unwrap_or("");
        let usuarios = self.usuarios();
        let entrada = usuarios.get(&usuario);
        let guardado = entrada.and_then(|e| e["auth"].as_str()).filter(|a| a.starts_with("$argon2id$"));
        // O Argon2id roda sempre, também sem usuário ou sem senha: a mesma demora para todos os erros.
        let certo = confere(guardado.unwrap_or(hash_de_ninguem()), senha) && guardado.is_some();
        let (Some(entrada), true, false) = (entrada, certo, senha.is_empty()) else {
            lista.push(Instant::now());
            return Err(if lista.len() >= FALHAS_MAX { FalhaLogin::Devagar } else { FalhaLogin::Negado });
        };
        drop(falhas);
        let escopos = escopos_de(entrada);
        let dias = if pedido.device.as_deref() == Some("app") { 365 } else { 30 };
        let validade = agora_ms() + dias * DIA_MS;
        let mut bytes = [0u8; 32];
        getrandom::fill(&mut bytes).expect("aleatório do sistema");
        let token = base64::engine::general_purpose::URL_SAFE_NO_PAD.encode(bytes);
        self.servidor
            .lock()
            .execute(
                "INSERT INTO sessoes (hash, usuario, escopos, validade, marca) VALUES (?1, ?2, ?3, ?4, ?5)",
                params![sha256_hex(&token), usuario, serde_json::to_string(&escopos).unwrap(), validade, marca(entrada)],
            )
            .expect("gravar a sessão");
        Ok(RespostaLogin { token, scopes: escopos, expires: validade })
    }

    /// A sessão do token, com o usuário como ele está agora: saiu, trocou a senha ou venceu, acabou; e só os
    /// espaços que ele ainda tem.
    pub fn sessao(&self, token: &str) -> Option<Sessao> {
        let linha: Option<(String, i64, String)> = self
            .servidor
            .lock()
            .query_row("SELECT usuario, validade, marca FROM sessoes WHERE hash = ?1", [sha256_hex(token)], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)))
            .optional()
            .ok()
            .flatten();
        let (usuario, validade, marca_guardada) = linha?;
        if validade <= agora_ms() {
            return None;
        }
        let usuarios = self.usuarios();
        let entrada = usuarios.get(&usuario)?;
        if marca_guardada.is_empty() || !mesmo_texto(&marca_guardada, &marca(entrada)) {
            return None;
        }
        // Os de hoje: um espaço dado ou tirado em `usuarios.json` vale sem entrar de novo.
        Some(Sessao { usuario, escopos: escopos_de(entrada) })
    }
}

#[cfg(test)]
pub mod teste {
    use super::*;
    use std::collections::HashMap;
    use std::sync::{Mutex, OnceLock};

    /// O `auth` de `usuarios.json` para [usuario] com [senha], feito uma vez por par (o Argon2id custa).
    pub fn hash(usuario: &str, senha: &str) -> String {
        static FEITOS: OnceLock<Mutex<HashMap<(String, String), String>>> = OnceLock::new();
        let mut feitos = FEITOS.get_or_init(Default::default).lock().unwrap();
        feitos.entry((usuario.into(), senha.into())).or_insert_with(|| hash_da_senha(senha)).clone()
    }

    pub fn pedido(usuario: &str, senha: &str) -> PedidoLogin {
        PedidoLogin {
            user: Some(usuario.into()),
            device: Some("app".into()),
            password: Some(senha.into()),
        }
    }
}

#[cfg(test)]
mod testes {
    use super::*;

    fn pasta_com(usuarios: serde_json::Value) -> tempfile::TempDir {
        let dir = tempfile::tempdir().unwrap();
        std::fs::write(dir.path().join("usuarios.json"), usuarios.to_string()).unwrap();
        dir
    }

    fn teste_abc() -> serde_json::Value {
        serde_json::json!({"teste": {"auth": teste::hash("teste", "abc"), "scopes": ["eu", "p-teste"]}})
    }

    fn login(a: &Acesso, user: &str, senha: &str) -> Result<RespostaLogin, FalhaLogin> {
        a.login(&teste::pedido(user, senha), "1.2.3.4")
    }

    #[test]
    fn login_certo_da_token_e_escopos() {
        let dir = pasta_com(teste_abc());
        let a = Acesso::abrir(dir.path()).unwrap();
        let r = login(&a, "Teste ", "abc").unwrap();
        assert_eq!(r.scopes, vec!["eu", "p-teste"]);
        let s = a.sessao(&r.token).unwrap();
        assert_eq!(s.usuario, "teste");
        assert_eq!(s.escopos, vec!["eu", "p-teste"]);
    }

    #[test]
    fn senha_errada_e_usuario_inexistente_dao_o_mesmo_401() {
        let dir = pasta_com(teste_abc());
        let a = Acesso::abrir(dir.path()).unwrap();
        assert!(matches!(login(&a, "teste", "errada"), Err(FalhaLogin::Negado)));
        assert!(matches!(login(&a, "ninguem", "abc"), Err(FalhaLogin::Negado)));
        assert!(matches!(login(&a, "teste", ""), Err(FalhaLogin::Negado)));
    }

    #[test]
    fn quinta_falha_seguida_da_429() {
        let dir = pasta_com(teste_abc());
        let a = Acesso::abrir(dir.path()).unwrap();
        for _ in 0..4 {
            assert!(matches!(login(&a, "teste", "errada"), Err(FalhaLogin::Negado)));
        }
        assert!(matches!(login(&a, "teste", "errada"), Err(FalhaLogin::Devagar)));
        // Travado: nem a certa entra até passar o prazo.
        assert!(matches!(login(&a, "teste", "abc"), Err(FalhaLogin::Devagar)));
    }

    #[test]
    fn trocar_a_senha_derruba_a_sessao() {
        let dir = pasta_com(teste_abc());
        let a = Acesso::abrir(dir.path()).unwrap();
        let r = login(&a, "teste", "abc").unwrap();
        let nova = serde_json::json!({"teste": {"auth": sha256_hex("xyz"), "scopes": ["eu", "p-teste"]}});
        std::thread::sleep(std::time::Duration::from_millis(20));
        std::fs::write(dir.path().join("usuarios.json"), nova.to_string()).unwrap();
        assert!(a.sessao(&r.token).is_none());
    }

    #[test]
    fn escopo_tirado_some_da_sessao() {
        let dir = pasta_com(teste_abc());
        let a = Acesso::abrir(dir.path()).unwrap();
        let r = login(&a, "teste", "abc").unwrap();
        let menos = serde_json::json!({"teste": {"auth": teste::hash("teste", "abc"), "scopes": ["eu"]}});
        std::thread::sleep(std::time::Duration::from_millis(20));
        std::fs::write(dir.path().join("usuarios.json"), menos.to_string()).unwrap();
        assert_eq!(a.sessao(&r.token).unwrap().escopos, vec!["eu"]);
    }

    #[test]
    fn escopo_novo_vale_sem_entrar_de_novo() {
        let dir = pasta_com(teste_abc());
        let a = Acesso::abrir(dir.path()).unwrap();
        let r = login(&a, "teste", "abc").unwrap();
        let mais = serde_json::json!({"teste": {"auth": teste::hash("teste", "abc"), "scopes": ["eu", "p-teste", "global"]}});
        std::thread::sleep(std::time::Duration::from_millis(20));
        std::fs::write(dir.path().join("usuarios.json"), mais.to_string()).unwrap();
        assert_eq!(a.sessao(&r.token).unwrap().escopos, vec!["eu", "p-teste", "global"]);
    }

    #[test]
    fn o_hash_guardado_e_argon2id_com_sal_proprio() {
        let (a, b) = (hash_da_senha("abc"), hash_da_senha("abc"));
        assert!(a.starts_with("$argon2id$v=19$m=65536,t=3,p=4$"), "{a}");
        assert_ne!(a, b, "cada hash com o seu sal");
        assert!(confere(&a, "abc") && confere(&b, "abc"));
        assert!(!confere(&a, "abd") && !confere(&a, ""));
    }

    #[test]
    fn o_hash_antigo_nao_entra_mais() {
        // O SHA-256 do PBKDF2 de teste/abc, como era até 23/12/2026.
        let dir = pasta_com(serde_json::json!({"teste": {"auth": "e4376f5f2e76ca68b161ba1b23e1021ebe5c131f806aa2c20bdfb7921bd503b3", "scopes": ["eu"]}}));
        let a = Acesso::abrir(dir.path()).unwrap();
        assert!(matches!(login(&a, "teste", "abc"), Err(FalhaLogin::Negado)));
    }

    /// `LoginKeys.servidor('abc')`, gerado uma vez no Dart.
    const HASH_DO_DART: &str = "$argon2id$v=19$m=65536,t=3,p=4$99t6BGCiA5/Qum4hrwuPHA$4fai5m7hlPmnGOfkSqnBsWx/b7Nj4LJvSgInd+E9BHg";

    #[test]
    fn o_argon2id_do_app_e_o_mesmo() {
        // `LoginKeys.servidor('abc')` feito no Dart (pointycastle): o Rust confere.
        assert!(confere(HASH_DO_DART, "abc"));
        assert!(!confere(HASH_DO_DART, "abd"));
        // E o `LoginKeys.auth` do Worker (19 MiB, 2 passadas, sal do usuário), byte a byte.
        let params = argon2::Params::new(19456, 2, 1, Some(32)).unwrap();
        let mut saida = [0u8; 32];
        argon2::Argon2::new(argon2::Algorithm::Argon2id, argon2::Version::V0x13, params)
            .hash_password_into(b"senha boa de teste", b"aupp-login:ana", &mut saida)
            .unwrap();
        assert_eq!(base64::engine::general_purpose::URL_SAFE.encode(saida), "KGntS-It5rztex7r6VD-T2hj8eDW3WnZIiGLT4dpmfI=");
    }
}
