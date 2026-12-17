//! O catálogo de bancos e tags conhecidas (`lib/components/known-tags.dart`: `KnownTag`), só o que a
//! sincronização usa: nome, tipo e palavras que identificam o banco. Gerado do arquivo Dart; mudou lá, gerar de novo.

use regex::Regex;

#[derive(Debug, Clone, Copy, PartialEq)]
pub enum Tipo {
    Banco,
    Metodo,
    Origem,
}

pub struct Tag {
    pub nome: &'static str,
    pub tipo: Tipo,
    pub palavras: &'static [&'static str],
}

pub const TAGS: &[Tag] = &[
    Tag {
        nome: "Nubank",
        tipo: Tipo::Banco,
        palavras: &["nubank", "nu financeira", "nu pagamentos", "nu invest", "nu reserva"],
    },
    Tag {
        nome: "Nubank PJ",
        tipo: Tipo::Banco,
        palavras: &["nubank empresas"],
    },
    Tag { nome: "C6", tipo: Tipo::Banco, palavras: &["c6"] },
    Tag {
        nome: "Mercado Pago",
        tipo: Tipo::Banco,
        palavras: &["mercado pago", "mercadopago", "cofrinho"],
    },
    Tag {
        nome: "Itaú",
        tipo: Tipo::Banco,
        palavras: &["itau", "itaú", "unibanco"],
    },
    Tag {
        nome: "Bradesco",
        tipo: Tipo::Banco,
        palavras: &["bradesco"],
    },
    Tag {
        nome: "Santander",
        tipo: Tipo::Banco,
        palavras: &["santander"],
    },
    Tag {
        nome: "Banco do Brasil",
        tipo: Tipo::Banco,
        palavras: &["banco do brasil", "bb"],
    },
    Tag {
        nome: "Caixa",
        tipo: Tipo::Banco,
        palavras: &["caixa economica", "caixa econômica", "caixa"],
    },
    Tag {
        nome: "Inter",
        tipo: Tipo::Banco,
        palavras: &["inter", "banco inter"],
    },
    Tag { nome: "BTG", tipo: Tipo::Banco, palavras: &["btg"] },
    Tag { nome: "XP", tipo: Tipo::Banco, palavras: &["xp"] },
    Tag {
        nome: "Rico",
        tipo: Tipo::Banco,
        palavras: &["rico"],
    },
    Tag {
        nome: "Clear",
        tipo: Tipo::Banco,
        palavras: &["clear"],
    },
    Tag {
        nome: "AUVP",
        tipo: Tipo::Banco,
        palavras: &["auvp"],
    },
    Tag {
        nome: "PicPay",
        tipo: Tipo::Banco,
        palavras: &["picpay"],
    },
    Tag {
        nome: "PagBank",
        tipo: Tipo::Banco,
        palavras: &["pagbank", "pagseguro"],
    },
    Tag {
        nome: "Sicredi",
        tipo: Tipo::Banco,
        palavras: &["sicredi"],
    },
    Tag {
        nome: "Sicoob",
        tipo: Tipo::Banco,
        palavras: &["sicoob"],
    },
    Tag {
        nome: "Banrisul",
        tipo: Tipo::Banco,
        palavras: &["banrisul"],
    },
    Tag {
        nome: "Neon",
        tipo: Tipo::Banco,
        palavras: &["neon"],
    },
    Tag {
        nome: "Original",
        tipo: Tipo::Banco,
        palavras: &["banco original"],
    },
    Tag {
        nome: "Modal",
        tipo: Tipo::Banco,
        palavras: &["modal", "modalmais"],
    },
    Tag {
        nome: "Avenue",
        tipo: Tipo::Banco,
        palavras: &["avenue"],
    },
    Tag {
        nome: "Toro",
        tipo: Tipo::Banco,
        palavras: &["toro"],
    },
    Tag {
        nome: "Genial",
        tipo: Tipo::Banco,
        palavras: &["genial"],
    },
    Tag {
        nome: "Órama",
        tipo: Tipo::Banco,
        palavras: &["orama", "órama"],
    },
    Tag {
        nome: "Warren",
        tipo: Tipo::Banco,
        palavras: &["warren"],
    },
    Tag {
        nome: "Ágora",
        tipo: Tipo::Banco,
        palavras: &["agora investimentos", "ágora"],
    },
    Tag {
        nome: "Will Bank",
        tipo: Tipo::Banco,
        palavras: &["will bank", "willbank"],
    },
    Tag {
        nome: "Safra",
        tipo: Tipo::Banco,
        palavras: &["safra"],
    },
    Tag {
        nome: "BV",
        tipo: Tipo::Banco,
        palavras: &["banco bv", "bv financeira", "votorantim"],
    },
    Tag {
        nome: "Next",
        tipo: Tipo::Banco,
        palavras: &["next"],
    },
    Tag {
        nome: "Banco Pan",
        tipo: Tipo::Banco,
        palavras: &["banco pan", "pan"],
    },
    Tag {
        nome: "Stone",
        tipo: Tipo::Banco,
        palavras: &["stone"],
    },
    Tag {
        nome: "Binance",
        tipo: Tipo::Banco,
        palavras: &["binance"],
    },
    Tag { nome: "OKX", tipo: Tipo::Banco, palavras: &["okx"] },
    Tag { nome: "Pix", tipo: Tipo::Metodo, palavras: &[] },
    Tag {
        nome: "Crédito", tipo: Tipo::Metodo, palavras: &[]
    },
    Tag { nome: "Débito", tipo: Tipo::Metodo, palavras: &[] },
    Tag { nome: "Boleto", tipo: Tipo::Metodo, palavras: &[] },
    Tag {
        nome: "Dinheiro",
        tipo: Tipo::Metodo,
        palavras: &[],
    },
    Tag {
        nome: "Transferência",
        tipo: Tipo::Metodo,
        palavras: &[],
    },
    Tag {
        nome: "Vale alimentação",
        tipo: Tipo::Metodo,
        palavras: &[],
    },
    Tag { nome: "Manual", tipo: Tipo::Origem, palavras: &[] },
    Tag { nome: "Virtual", tipo: Tipo::Origem, palavras: &[] },
    Tag {
        nome: "Estimativa",
        tipo: Tipo::Origem,
        palavras: &[],
    },
    Tag {
        nome: "Fora do orçamento",
        tipo: Tipo::Origem,
        palavras: &[],
    },
    Tag {
        nome: "Entre contas",
        tipo: Tipo::Origem,
        palavras: &[],
    },
    Tag {
        nome: "Outra pessoa",
        tipo: Tipo::Origem,
        palavras: &[],
    },
    Tag { nome: "Oculto", tipo: Tipo::Origem, palavras: &[] },
    Tag { nome: SUMIU, tipo: Tipo::Origem, palavras: &[] },
];

/// A tag do lançamento cuja transação sumiu da Dinzo.
pub const SUMIU: &str = "Sumiu da Dinzo";

/// Outras grafias (como os conectores dos bancos se chamam).
const APELIDOS: &[(&str, &str)] = &[
    ("c6 bank", "c6"),
    ("btg pactual", "btg"),
    ("btg pactual empresas", "btg"),
    ("rico investimentos", "rico"),
    ("auvp capital", "auvp"),
    ("nubank empresas", "nubank pj"),
    ("mercadopago", "mercado pago"),
    ("itau", "itaú"),
    ("itaú unibanco", "itaú"),
    ("banco inter", "inter"),
    ("xp investimentos", "xp"),
    ("caixa econômica federal", "caixa"),
    ("orama", "órama"),
    ("agora", "ágora"),
    ("credito", "crédito"),
    ("debito", "débito"),
    ("transferencia", "transferência"),
    ("espécie", "dinheiro"),
    ("especie", "dinheiro"),
    ("dinheiro vivo", "dinheiro"),
];

fn compacto(chave: &str) -> String {
    chave.replace(' ', "")
}

/// A tag pelo nome, um apelido ou o nome sem espaços (`KnownTag.of`).
pub fn de(tag: &str) -> Option<&'static Tag> {
    let chave = tag.trim().to_lowercase();
    let chave = APELIDOS.iter().find(|(a, _)| *a == chave).map(|(_, b)| b.to_string()).unwrap_or(chave);
    if let Some(t) = TAGS.iter().find(|t| t.nome.to_lowercase() == chave) {
        return Some(t);
    }
    let c = compacto(&chave);
    TAGS.iter()
        .find(|t| compacto(&t.nome.to_lowercase()) == c)
        .or_else(|| APELIDOS.iter().find(|(a, _)| compacto(a) == c).and_then(|(_, b)| TAGS.iter().find(|t| t.nome.to_lowercase() == *b)))
}

/// O banco citado num texto livre (`KnownTag.bankIn`): o nome exato primeiro, depois a palavra-chave inteira
/// mais longa.
pub fn banco_em(texto: &str) -> Option<&'static Tag> {
    if let Some(t) = de(texto).filter(|t| t.tipo == Tipo::Banco) {
        return Some(t);
    }
    let baixo = texto.to_lowercase();
    let mut melhor = None;
    let mut tamanho = 0;
    for banco in TAGS.iter().filter(|t| t.tipo == Tipo::Banco) {
        for palavra in banco.palavras {
            if palavra.chars().count() <= tamanho {
                continue;
            }
            let padrao = Regex::new(&format!("(^|[^a-zà-ú0-9]){}($|[^a-zà-ú0-9])", regex::escape(palavra))).expect("padrão");
            if padrao.is_match(&baixo) {
                melhor = Some(banco);
                tamanho = palavra.chars().count();
            }
        }
    }
    melhor
}

#[cfg(test)]
mod testes {
    use super::*;

    #[test]
    fn acha_o_banco_pelo_nome_apelido_ou_palavra() {
        assert_eq!(banco_em("C6 Bank").map(|t| t.nome), Some("C6"));
        assert_eq!(banco_em("BTGPactual").map(|t| t.nome), Some("BTG"));
        assert_eq!(banco_em("pix enviado para nu pagamentos sa").map(|t| t.nome), Some("Nubank"));
        assert!(banco_em("padaria do zé").is_none());
        assert_eq!(de("credito").map(|t| t.nome), Some("Crédito"));
    }
}
