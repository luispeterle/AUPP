//! Um banco SQLite por espaço, em `<dados>/bancos/<espaço>.db`. Cada um tem uma conexão só, atrás de um mutex:
//! tudo de um espaço passa por ela, uma coisa por vez, como no app de antes.

use std::collections::BTreeMap;
use std::fmt;
use std::path::Path;

use parking_lot::Mutex;
use rusqlite::Connection;

/// A versão do esquema que este servidor conhece.
pub const VERSAO: i64 = 40;

pub struct Bancos {
    espacos: BTreeMap<String, Mutex<Connection>>,
}

/// O esquema de hoje, para um banco novo.
pub const ESQUEMA: &str = include_str!("../tests/esquema_v40.sql");

#[derive(Debug)]
pub enum Erro {
    Negado,
    NaoExiste(String),
    Banco(rusqlite::Error),
    Argumento(String),
    JaExiste(String),
}

impl Erro {
    /// Uma gravação que o SQLite recusou por estar só lendo (`query_only`).
    pub fn so_leitura(&self) -> bool {
        matches!(self, Erro::Banco(rusqlite::Error::SqliteFailure(e, _)) if e.code == rusqlite::ErrorCode::ReadOnly)
    }

    pub fn codigo(&self) -> &'static str {
        match self {
            Erro::Negado => "negado",
            Erro::NaoExiste(_) => "nao_existe",
            Erro::Banco(_) => "banco",
            Erro::Argumento(_) => "argumento",
            Erro::JaExiste(_) => "ja_existe",
        }
    }
}

impl fmt::Display for Erro {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Erro::Negado => write!(f, "Sem acesso a este espaço"),
            Erro::NaoExiste(o) => write!(f, "Não existe: {o}"),
            Erro::Banco(e) => write!(f, "Erro no banco: {e}"),
            Erro::Argumento(m) => write!(f, "{m}"),
            Erro::JaExiste(o) => write!(f, "Já existe: {o}"),
        }
    }
}

impl From<rusqlite::Error> for Erro {
    fn from(e: rusqlite::Error) -> Erro {
        Erro::Banco(e)
    }
}

/// Abre um banco com os pragmas do servidor e confere a versão.
pub fn abrir_banco(caminho: &Path) -> anyhow::Result<Connection> {
    let con = Connection::open(caminho)?;
    con.pragma_update(None, "journal_mode", "WAL")?;
    con.pragma_update(None, "synchronous", "NORMAL")?;
    con.pragma_update(None, "cache_size", -65536)?;
    con.busy_timeout(std::time::Duration::from_secs(5))?;
    let mut versao: i64 = con.pragma_query_value(None, "user_version", |r| r.get(0))?;
    if versao == 39 {
        // 40: o IOF aponta a compra que ele taxa (`iof_link`).
        con.execute_batch("BEGIN; ALTER TABLE records ADD COLUMN iof_link TEXT; PRAGMA user_version = 40; COMMIT;")?;
        versao = 40;
    }
    anyhow::ensure!(versao == VERSAO, "{}: banco na versão {versao}, o servidor conhece a {VERSAO}", caminho.display());
    Ok(con)
}

impl Bancos {
    pub fn abrir(dados: &Path) -> anyhow::Result<Bancos> {
        let pasta = dados.join("bancos");
        std::fs::create_dir_all(&pasta)?;
        let mut espacos = BTreeMap::new();
        for entrada in std::fs::read_dir(&pasta)? {
            let caminho = entrada?.path();
            if caminho.extension().and_then(|e| e.to_str()) != Some("db") {
                continue;
            }
            let nome = caminho.file_stem().and_then(|n| n.to_str()).expect("nome do banco").to_string();
            let con = abrir_banco(&caminho)?;
            let agora = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH)?.as_millis() as i64;
            crate::historico::podar(&con, agora)?;
            espacos.insert(nome, Mutex::new(con));
        }
        Ok(Bancos { espacos })
    }

    pub fn espacos(&self) -> Vec<String> {
        self.espacos.keys().cloned().collect()
    }

    /// Roda [f] com a conexão do espaço, sozinho nela.
    pub fn com<T>(&self, espaco: &str, f: impl FnOnce(&mut Connection) -> Result<T, Erro>) -> Result<T, Erro> {
        let con = self.espacos.get(espaco).ok_or_else(|| Erro::NaoExiste(format!("espaço {espaco}")))?;
        f(&mut con.lock())
    }
}

#[cfg(test)]
pub mod teste {
    use super::*;
    use std::path::PathBuf;

    /// Um banco vazio do esquema de hoje em `<dir>/bancos/<espaço>.db`.
    pub fn banco_vazio(dir: &Path, espaco: &str) -> PathBuf {
        let pasta = dir.join("bancos");
        std::fs::create_dir_all(&pasta).unwrap();
        let caminho = pasta.join(format!("{espaco}.db"));
        let con = Connection::open(&caminho).unwrap();
        con.execute_batch(ESQUEMA).unwrap();
        con.pragma_update(None, "user_version", VERSAO).unwrap();
        caminho
    }
}

#[cfg(test)]
mod testes {
    use super::*;

    #[test]
    fn abre_cada_espaco_da_pasta() {
        let dir = tempfile::tempdir().unwrap();
        teste::banco_vazio(dir.path(), "eu");
        teste::banco_vazio(dir.path(), "p-teste");
        let b = Bancos::abrir(dir.path()).unwrap();
        assert_eq!(b.espacos(), vec!["eu".to_string(), "p-teste".to_string()]);
    }

    #[test]
    fn recusa_banco_de_outra_versao() {
        let dir = tempfile::tempdir().unwrap();
        let p = teste::banco_vazio(dir.path(), "eu");
        rusqlite::Connection::open(&p).unwrap().pragma_update(None, "user_version", 38).unwrap();
        let e = Bancos::abrir(dir.path()).err().unwrap().to_string();
        assert!(e.contains("versão 38"), "{e}");
    }

    #[test]
    fn banco_da_39_ganha_o_vinculo_do_iof() {
        let dir = tempfile::tempdir().unwrap();
        let p = teste::banco_vazio(dir.path(), "eu");
        {
            let con = rusqlite::Connection::open(&p).unwrap();
            con.execute_batch("ALTER TABLE records DROP COLUMN iof_link; PRAGMA user_version = 39;").unwrap();
        }
        let b = Bancos::abrir(dir.path()).unwrap();
        b.com("eu", |con| {
            con.execute("INSERT INTO records (datetime, value, iof_link) VALUES (1, -1.0, 'x')", [])?;
            let v: i64 = con.pragma_query_value(None, "user_version", |r| r.get(0))?;
            assert_eq!(v, VERSAO);
            Ok(())
        })
        .unwrap();
    }

    #[test]
    fn espaco_desconhecido_e_nao_existe() {
        let dir = tempfile::tempdir().unwrap();
        teste::banco_vazio(dir.path(), "eu");
        let b = Bancos::abrir(dir.path()).unwrap();
        assert_eq!(b.com("outro", |_| Ok::<(), Erro>(())).unwrap_err().codigo(), "nao_existe");
    }
}
