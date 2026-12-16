//! Os títulos como o app guarda (`lib/helpers/title-case.dart`: `titleCasePtBr`): cada palavra com a primeira
//! maiúscula, os conectores em minúscula, siglas em maiúscula, e o que foi escrito com maiúsculas de propósito fica.

use std::sync::LazyLock;

use regex::Regex;

const SIGLAS: &[&str] = &[
    "ir", "irpf", "iof", "cdb", "lci", "lca", "cri", "cra", "rdb", "fii", "fiis", "etf", "bdr", "cdi", "ipca", "mei", "inss", "iptu", "ipva", "fgts", "cpf",
    "cnpj", "ted", "doc", "pj", "pf", "btg", "xp", "bb", "c6", "btc", "xmr", "usd", "brl", "okx", "nf", "nfe", "obd", "tv", "pc", "sus", "cpap", "iptv",
    "irrf", "darf", "dctf", "icms", "csll", "pis", "cofins", "nfse", "usb", "hdmi", "ssd", "gpu", "cpu", "ram",
];

const CONECTORES: &[&str] = &[
    "a", "à", "ao", "aos", "as", "às", "o", "os", "e", "ou", "é", "de", "da", "do", "das", "dos", "d", "em", "na", "no", "nas", "nos", "num", "numa", "com",
    "sem", "por", "pra", "pras", "para", "pela", "pelo", "pelas", "pelos", "um", "uma",
];

static MINUSCULA: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"\p{Ll}").unwrap());
static MAIUSCULA: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"\p{Lu}").unwrap());
static LETRA: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"\p{L}").unwrap());
// O Dart olha à frente (`(?=…)`); aqui o caractere seguinte é consumido: para saber se casa, dá no mesmo.
static GRITADO: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"(^|[\s\-/|*])\p{Lu}{4,}($|[\s\-/|*.,])").unwrap());
static PALAVRA: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"[^\s\-/]+").unwrap());
static PONTAS: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"^[^\p{L}\p{N}]+|[^\p{L}\p{N}]+$").unwrap());
static PONTUADA: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"^(\p{L}\.)+\p{L}$").unwrap());
static DIGITO: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"\d").unwrap());

/// `_keepsCapitals`: maiúsculas de propósito (misturadas, com número, ou sigla curta num título que não grita).
fn mantem(palavra: &str, gritado: bool) -> bool {
    let letras: String = palavra.chars().filter(|c| c.is_alphabetic()).collect();
    if letras.chars().count() < 2 {
        return false;
    }
    let resto: String = letras.chars().skip(1).collect();
    if !MAIUSCULA.is_match(&resto) {
        return false;
    }
    if MINUSCULA.is_match(&letras) {
        return true;
    }
    DIGITO.is_match(palavra) || (!gritado && letras.chars().count() <= 3)
}

pub fn titulo_pt_br(texto: &str) -> String {
    let gritado = (!MINUSCULA.is_match(texto) && LETRA.find_iter(texto).count() > 3) || GRITADO.is_match(texto);
    let mut primeira = true;
    PALAVRA
        .replace_all(texto, |c: &regex::Captures| {
            let escrita = &c[0];
            let palavra = escrita.to_lowercase();
            let nua = PONTAS.replace_all(&palavra, "").into_owned();
            let conector = !primeira && CONECTORES.contains(&nua.as_str());
            primeira = false;
            if mantem(escrita, gritado) {
                return escrita.to_string();
            }
            if conector {
                return palavra;
            }
            if SIGLAS.contains(&nua.as_str()) || PONTUADA.is_match(&nua) {
                return palavra.to_uppercase();
            }
            // A primeira letra maiúscula, pulando a pontuação da frente; começando por número, fica.
            let Some((i, c)) = palavra.char_indices().find(|(_, c)| c.is_alphanumeric()) else { return palavra };
            if !c.is_alphabetic() {
                return palavra;
            }
            format!("{}{}{}", &palavra[..i], c.to_uppercase(), &palavra[i + c.len_utf8()..])
        })
        .into_owned()
}

#[cfg(test)]
mod testes {
    use super::*;

    #[test]
    fn a_title_all_in_capitals_is_fully_converted() {
        assert_eq!(titulo_pt_br("PAÇOCA DE GOIABA"), "Paçoca de Goiaba");
        assert_eq!(titulo_pt_br("IR SOBRE RESGATE CDB - NU FINANCEIRA S.A."), "IR Sobre Resgate CDB - Nu Financeira S.A.");
    }

    #[test]
    fn lowercase_words_get_their_first_letter_up_connectors_stay() {
        assert_eq!(titulo_pt_br("mae ajud tenis"), "Mae Ajud Tenis");
        assert_eq!(titulo_pt_br("Pre e intra treino"), "Pre e Intra Treino");
        assert_eq!(titulo_pt_br("Cpap 10/12"), "CPAP 10/12");
        assert_eq!(titulo_pt_br("guarda-chuva"), "Guarda-Chuva");
    }

    #[test]
    fn what_was_written_with_capitals_on_purpose_stays() {
        for t in [
            "Encerramento Caixinha NX2",
            "AliExpress",
            "NickXbox",
            "Truthear RED",
            "RD",
            "Xteink X4 Pro",
            "IPTV Bras",
        ] {
            assert_eq!(titulo_pt_br(t), t);
        }
        assert_eq!(titulo_pt_br("iPhone novo"), "iPhone Novo");
    }

    #[test]
    fn a_long_word_in_capitals_inside_a_title_is_a_name_the_bank_shouted() {
        assert_eq!(titulo_pt_br("Pix recebido de FULANO DE TAL"), "Pix Recebido de Fulano de Tal");
    }

    #[test]
    fn running_it_again_changes_nothing() {
        for t in ["PAÇOCA DE GOIABA", "mae ajud tenis", "AliExpress x"] {
            assert_eq!(titulo_pt_br(&titulo_pt_br(t)), titulo_pt_br(t));
        }
    }
}
