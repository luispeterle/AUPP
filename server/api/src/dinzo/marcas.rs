//! As marcas que o app reconhece no texto do banco (`lib/records/merchant-brands.dart`: `MerchantBrands`), para tirar
//! do título o nome da loja que o logo já diz. As das extensões privadas vêm de `marcas.json` nos segredos
//! (`[{"id", "padrao", "nome"}]`), na frente das públicas, como o `register` do app.

use std::sync::LazyLock;

use regex::Regex;

pub struct Marca {
    pub id: String,
    pub padrao: Regex,
    pub nome: Option<Regex>,
    nome_texto: Option<String>,
}

/// (id, padrão, nome) das públicas, na ordem do app.
const PUBLICAS: &[(&str, &str, Option<&str>)] = &[
    ("shopee", r#"SHOPEE|\bSHPP\b|MAREE INSTITUICAO"#, Some(r#"SHOPEE"#)),
    ("tiktok", r#"TIKTOK|BYTEDANCE"#, Some(r#"TIKTOK ?SH(?:OP)?\b"#)),
    ("mercadolivre", r#"MERCADO ?LIVRE|MERCADO ?LIBRE|MELIMAIS|\bMELI\+"#, Some(r#"MERCADO ?LIVRE|MERCADO ?LIBRE"#)),
    ("aliexpress", r#"ALIEXPRESS"#, Some(r#"ALIEXPRESS"#)),
    ("amazon", r#"AMAZON"#, Some(r#"AMAZON"#)),
    ("uber", r#"\bUBER"#, None),
    ("youtube", r#"YOUTUB|\bYT PREMIUM"#, None),
    ("google", r#"\bGOOGLE"#, None),
    ("claude", r#"ANTHROPIC|\bCLAUDE\b"#, None),
    ("nubank", r#"NUBANK|\bNU SEGURO|\bNU PAGAMENTOS"#, None),
    ("c6", r#"\bC6 ?TAG|\bC6 ?BANK"#, None),
    ("wise", r#"\bWISE\b"#, None),
    ("okx", r#"\bOKX\b"#, None),
    ("tuta", r#"TUTANOTA|\bTUTA\b"#, None),
    ("steam", r#"\bSTEAM"#, None),
    ("xbox", r#"XBOX"#, None),
    ("alura", r#"\bALURA\b"#, None),
    ("petrobras", r#"PETROBRAS|PREMMIA|\bPODIUM\b"#, None),
    ("motiva", r#"VIA ?COSTEIRA|\bVIA ?SUL\b|\bCCR\b|MOTIVA RODOVIAS"#, None),
    ("cacaushow", r#"CACAU SHOW"#, None),
    ("americanas", r#"AMERICANAS"#, None),
    ("olx", r#"\bOLX\b"#, None),
    ("milkymoo", r#"MILKY ?MOO"#, None),
    ("ifood", r#"IFOOD|\bIFD\*"#, None),
    ("panvel", r#"PANVEL"#, None),
    ("growth", r#"GROWTH SUPPLEMENTS|^GROWTH\b|\|GROWTH\b"#, None),
    ("brunx", r#"BRUNX"#, None),
    ("receita", r#"MINISTERIO DA FAZENDA|RECEITA FEDERAL"#, None),
    ("mercadopago", r#"MERCADO ?PAGO"#, None),
];

/// Como a loja se chama quando o título, sem ela, não diz nada ("DL*TIKTOK SHOP H").
const NOMES: &[(&str, &str)] = &[("tiktok", "TikTok Shop")];

/// O `\\b` do Dart só conta letras ASCII como palavra: o mesmo aqui.
fn ascii(padrao: &str) -> String {
    padrao.replace(r"\b", r"(?-u:\b)")
}

fn marca(id: &str, padrao: &str, nome: Option<&str>) -> Option<Marca> {
    Some(Marca {
        id: id.into(),
        padrao: Regex::new(&format!("(?i){}", ascii(padrao))).ok()?,
        nome: nome.and_then(|n| Regex::new(&format!("(?i){}", ascii(n))).ok()),
        nome_texto: nome.map(ascii),
    })
}

static TODAS: LazyLock<Vec<Marca>> = LazyLock::new(|| {
    let privadas: Vec<serde_json::Value> = crate::segredos::ler("marcas.json").and_then(|t| serde_json::from_str(&t).ok()).unwrap_or_default();
    privadas
        .iter()
        .filter_map(|m| marca(m["id"].as_str()?, m["padrao"].as_str()?, m["nome"].as_str()))
        .chain(PUBLICAS.iter().filter_map(|(i, p, n)| marca(i, p, *n)))
        .collect()
});

fn do_texto(texto: &str) -> Option<&'static Marca> {
    TODAS.iter().find(|m| m.padrao.is_match(texto))
}

/// O título sem o nome da loja que o texto do banco cita (`withoutBrand`); vazio sobrando, o título como estava.
pub fn sem_marca(titulo: &str, texto_do_banco: Option<&str>) -> String {
    let Some(marca) = texto_do_banco.and_then(do_texto) else { return titulo.to_string() };
    let Some(n) = marca.nome_texto.as_deref() else { return titulo.to_string() };
    let inicio = Regex::new(&format!(r"(?i)^\s*(?:{n})(?-u:\b)\s*[-–:|*]?\s*")).expect("padrão");
    let fim = Regex::new(&format!(r"(?i)\s*[-–]?\s*(?-u:\b)(?:{n})\s*$")).expect("padrão");
    let sobra = fim.replacen(&inicio.replacen(titulo, 1, ""), 1, "").trim().to_string();
    if sobra.chars().filter(|c| c.is_alphabetic()).count() >= 3 {
        return sobra;
    }
    NOMES.iter().find(|(id, _)| *id == marca.id).map_or_else(|| titulo.to_string(), |(_, nome)| (*nome).to_string())
}

#[cfg(test)]
mod testes {
    use super::*;

    #[test]
    fn tira_a_loja_que_o_banco_cita() {
        assert_eq!(sem_marca("Shopee - Capa de Celular", Some("SHOPEE*LOJA")), "Capa de Celular");
        assert_eq!(sem_marca("Shopee", Some("SHOPEE*LOJA")), "Shopee");
        assert_eq!(sem_marca("Padaria", Some("PADARIA DO ZE")), "Padaria");
        assert_eq!(sem_marca("Fone Amazon", Some("AMAZON MARKETPLACE")), "Fone");
    }
}
