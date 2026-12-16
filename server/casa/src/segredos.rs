//! Os segredos do servidor, um por arquivo, em `AUPP_SEGREDOS` (padrão `~/.config/aupp/segredos`): `dinzo.txt`,
//! `brapi.txt`, `sec.txt`, `r2.txt`, `worker.txt` (o endereço do Worker) e `chaves/<espaço>.txt`. Nunca vão para o log.

use std::path::PathBuf;

pub fn pasta() -> PathBuf {
    std::env::var_os("AUPP_SEGREDOS")
        .map(PathBuf::from)
        .unwrap_or_else(|| PathBuf::from(std::env::var_os("HOME").expect("HOME")).join(".config/aupp/segredos"))
}

/// O segredo [nome] (o arquivo, sem espaços nas pontas); nenhum se o arquivo não existe ou está vazio.
pub fn ler(nome: &str) -> Option<String> {
    let texto = std::fs::read_to_string(pasta().join(nome)).ok()?;
    let texto = texto.trim();
    (!texto.is_empty()).then(|| texto.to_string())
}

#[cfg(test)]
mod testes {
    use super::*;

    #[test]
    fn le_o_arquivo_sem_as_pontas_e_ignora_o_que_falta() {
        let dir = tempfile::tempdir().unwrap();
        std::fs::write(dir.path().join("dinzo.txt"), "  abc\n").unwrap();
        std::fs::write(dir.path().join("vazio.txt"), "\n").unwrap();
        // SAFETY: só este teste mexe nesta variável.
        unsafe { std::env::set_var("AUPP_SEGREDOS", dir.path()) };
        assert_eq!(ler("dinzo.txt").as_deref(), Some("abc"));
        assert_eq!(ler("vazio.txt"), None);
        assert_eq!(ler("nao-existe.txt"), None);
    }
}
