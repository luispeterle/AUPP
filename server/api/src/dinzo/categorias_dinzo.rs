//! As categorias que a sincronização cria a partir da Dinzo (`DinzoSyncService.categoryFromDinzo`): o ícone de cada
//! uma (código do FontAwesome já como o app guarda; gerado do Dart) e a cor: a da Dinzo, ou um tom da cor da mãe.

use serde_json::{Map, Value, json};

/// Interrogação: sem ícone conhecido.
pub const ICONE_DUVIDA: i64 = 63;
/// `Colors.blueGrey`.
const CINZA_AZULADO: (u8, u8, u8) = (0x60, 0x7D, 0x8B);

const DAS_CATEGORIAS: &[(&str, i64)] = &[
    ("Alimentação", 63493),
    ("Assinaturas/Serviços", 62787),
    ("Compras", 62096),
    ("Cuidado Pessoal", 57438),
    ("Dívidas/Empréstimos", 62833),
    ("Educação", 61853),
    ("Impostos/Taxas", 63087),
    ("Investimentos", 62750),
    ("Lazer/Hobbies", 62874),
    ("Moradia", 61461),
    ("Outros", 61483),
    ("Pets", 61872),
    ("Salário", 62778),
    ("Saúde", 61681),
    ("Supermercado", 61562),
    ("Transporte", 61881),
    ("Vestuário", 63126),
    ("Viagens", 62896),
    ("Sem categoria", 63),
];

const DAS_SUBCATEGORIAS: &[(&str, i64)] = &[
    ("Restaurante", 63512),
    ("Delivery", 61980),
    ("Cafeteria", 63414),
    ("Padaria", 63468),
    ("Streamings", 61764),
    ("Televisão", 62060),
    ("Telefone/Celular", 61589),
    ("Jogos", 61723),
    ("Aplicativos", 62415),
    ("Cabeleireiro/Barbeiro", 61636),
    ("Higiene Pessoal", 57451),
    ("Manicure", 57437),
    ("Maquiagem", 58058),
    ("Cartão de Crédito", 61597),
    ("Cheque Especial", 62780),
    ("Consórcio", 58675),
    ("Empréstimo", 62656),
    ("Empréstimo Consignado", 62835),
    ("Encargos", 37),
    ("Financiamento", 63517),
    ("Renegociação", 62133),
    ("Cursos", 62748),
    ("Escola", 62793),
    ("Faculdade", 62721),
    ("Materiais e Livros", 61485),
    ("Anuidade Cartão", 61555),
    ("Imposto de Renda", 62832),
    ("Tarifa Bancária", 61852),
    ("Tributos", 62030),
    ("Aplicação", 57496),
    ("Juros", 37),
    ("Proventos", 58665),
    ("Retirada", 57495),
    ("Bares", 61692),
    ("Cinema", 61448),
    ("Esportes", 61923),
    ("Parques", 61883),
    ("Shows e Eventos", 61441),
    ("Teatro", 63024),
    ("Aluguel/Prestação", 61572),
    ("Condomínio", 61869),
    ("Diarista", 62746),
    ("Eletrodomésticos", 62743),
    ("Gás", 61549),
    ("IPTU", 63087),
    ("Internet", 61931),
    ("Luz", 61675),
    ("Móveis", 62648),
    ("Reformas", 63203),
    ("Seguro Residencial", 58640),
    ("Água", 57349),
    ("Presentes/Doações", 61547),
    ("Transferência", 62306),
    ("Acessórios Pet", 62935),
    ("Alimentação Pet", 58566),
    ("Banho/Tosa", 62156),
    ("Medicamentos", 62598),
    ("Veterinário", 61680),
    ("13° Salário", 62065),
    ("Aposentadoria", 58684),
    ("Comissão", 37),
    ("Férias", 62922),
    ("Hora extra", 61463),
    ("Trabalho", 61617),
    ("Vale alimentação", 61562),
    ("Academia", 62539),
    ("Consultas", 61680),
    ("Dentista", 62921),
    ("Exames", 62606),
    ("Farmácia", 62596),
    ("Plano Odontológico", 63022),
    ("Plano de Saúde", 61982),
    ("Seguro de Vida", 62445),
    ("Combustível", 62767),
    ("Estacionamento", 62784),
    ("IPVA", 62146),
    ("Lavação", 62928),
    ("Licenciamento", 62828),
    ("Manutenção", 61613),
    ("Multa", 61553),
    ("Pedágio", 61464),
    ("Prestação", 62948),
    ("Seguro do Carro", 62945),
    ("Taxi/Uber", 61882),
    ("Transporte Público", 61959),
    ("Acessórios", 62768),
    ("Calçados", 62795),
    ("Roupas", 62803),
    ("Hotel", 62006),
    ("Passagem", 61765),
    ("Passeio", 58671),
];

/// "a:r:g:b" (`serializeColorToString`) → (r, g, b).
pub fn ler_cor(texto: &str) -> Option<(u8, u8, u8)> {
    let p: Vec<u8> = texto.split(':').filter_map(|n| n.parse().ok()).collect();
    (p.len() == 4).then(|| (p[1], p[2], p[3]))
}

fn escrever_cor((r, g, b): (u8, u8, u8)) -> String {
    format!("255:{r}:{g}:{b}")
}

/// `_parseColor`: "#RRGGBB".
fn cor_hex(hex: &str) -> Option<(u8, u8, u8)> {
    let d = hex.replace(['#', '`'], "");
    if d.len() != 6 {
        return None;
    }
    let v = u32::from_str_radix(&d, 16).ok()?;
    Some(((v >> 16) as u8, (v >> 8) as u8, v as u8))
}

/// `_shade`: um tom mais claro ou mais escuro de [base], escolhido pelo nome (o `HSLColor` do Flutter).
pub fn tom((r, g, b): (u8, u8, u8), nome: &str) -> (u8, u8, u8) {
    let passo = (nome.encode_utf16().map(|c| c as i64).sum::<i64>() % 5 - 2) as f64;
    let (r, g, b) = (r as f64 / 255.0, g as f64 / 255.0, b as f64 / 255.0);
    let (max, min) = (r.max(g.max(b)), r.min(g.min(b)));
    let delta = max - min;
    let mut matiz = if max == 0.0 {
        0.0
    } else if max == r {
        60.0 * ((g - b) / delta).rem_euclid(6.0)
    } else if max == g {
        60.0 * ((b - r) / delta + 2.0)
    } else {
        60.0 * ((r - g) / delta + 4.0)
    };
    if matiz.is_nan() {
        matiz = 0.0;
    }
    let luz = (max + min) / 2.0;
    let saturacao = if min == max { 0.0 } else { (delta / (1.0 - (2.0 * luz - 1.0).abs())).clamp(0.0, 1.0) };
    let luz = (luz + passo * 0.08).clamp(0.2, 0.8);
    let croma = (1.0 - (2.0 * luz - 1.0).abs()) * saturacao;
    let segunda = croma * (1.0 - ((matiz / 60.0).rem_euclid(2.0) - 1.0).abs());
    let ajuste = luz - croma / 2.0;
    let (r, g, b) = match matiz {
        m if m < 60.0 => (croma, segunda, 0.0),
        m if m < 120.0 => (segunda, croma, 0.0),
        m if m < 180.0 => (0.0, croma, segunda),
        m if m < 240.0 => (0.0, segunda, croma),
        m if m < 300.0 => (segunda, 0.0, croma),
        _ => (croma, 0.0, segunda),
    };
    let c = |v: f64| ((v + ajuste) * 255.0).round() as u8;
    (c(r), c(g), c(b))
}

/// A mãe já gravada: nome, cor ("a:r:g:b") e ícone.
pub struct Mae<'a> {
    pub nome: &'a str,
    pub cor: Option<&'a str>,
    pub icone: Option<i64>,
}

/// A linha da categoria nova (o `toMap` de `categoryFromDinzo`).
pub fn categoria_da_dinzo(nome: &str, tipo: i64, mae: Option<&Mae>, cor_da_dinzo: Option<&str>) -> Map<String, Value> {
    let cor = match mae.and_then(|m| m.cor).and_then(ler_cor) {
        Some(base) => tom(base, nome),
        None => cor_da_dinzo.and_then(cor_hex).unwrap_or(CINZA_AZULADO),
    };
    let icone = DAS_SUBCATEGORIAS
        .iter()
        .chain(DAS_CATEGORIAS)
        .find(|(n, _)| *n == nome)
        .map(|(_, c)| *c)
        .or(mae.and_then(|m| m.icone))
        .unwrap_or(ICONE_DUVIDA);
    let j = json!({"name": nome, "category_type": tipo, "last_used": null, "record_count": null, "color": escrever_cor(cor),
        "is_archived": 0, "icon_emoji": null, "sort_order": 0, "parent_name": mae.map(|m| m.nome), "icon": icone});
    j.as_object().unwrap().clone()
}

#[cfg(test)]
mod testes {
    use super::*;

    #[test]
    fn o_tom_da_mae_e_igual_ao_do_flutter() {
        // (base, nome, resultado), gerados pelo app.
        for (base, nome, esperado) in [
            ("255:96:125:139", "Luz", "255:63:82:91"),
            ("255:96:125:139", "Água", "255:63:82:91"),
            ("255:96:125:139", "Restaurante", "255:79:103:115"),
            ("255:96:125:139", "Pedágio", "255:63:82:91"),
            ("255:96:125:139", "x", "255:63:82:91"),
            ("255:233:30:99", "Luz", "255:165:16:67"),
            ("255:233:30:99", "Água", "255:165:16:67"),
            ("255:233:30:99", "Restaurante", "255:202:20:82"),
            ("255:233:30:99", "Pedágio", "255:165:16:67"),
            ("255:233:30:99", "x", "255:165:16:67"),
            ("255:18:52:86", "Luz", "255:18:51:84"),
            ("255:18:52:86", "Água", "255:18:51:84"),
            ("255:18:52:86", "Restaurante", "255:18:51:84"),
            ("255:18:52:86", "Pedágio", "255:18:51:84"),
            ("255:18:52:86", "x", "255:18:51:84"),
            ("255:250:250:250", "Luz", "255:204:204:204"),
            ("255:250:250:250", "Água", "255:204:204:204"),
            ("255:250:250:250", "Restaurante", "255:204:204:204"),
            ("255:250:250:250", "Pedágio", "255:204:204:204"),
            ("255:250:250:250", "x", "255:204:204:204"),
        ] {
            assert_eq!(escrever_cor(tom(ler_cor(base).unwrap(), nome)), esperado, "{base} {nome}");
        }
    }

    #[test]
    fn icone_da_subcategoria_da_categoria_ou_da_mae() {
        assert_eq!(categoria_da_dinzo("Luz", 0, None, Some("#123456"))["color"], "255:18:52:86");
        let mae = Mae {
            nome: "Moradia",
            cor: Some("255:96:125:139"),
            icone: Some(7),
        };
        let sem_icone = categoria_da_dinzo("Algo novo", 0, Some(&mae), None);
        assert_eq!((sem_icone["icon"].as_i64(), sem_icone["parent_name"].as_str()), (Some(7), Some("Moradia")));
        assert_eq!(categoria_da_dinzo("Nada", 1, None, None)["icon"].as_i64(), Some(ICONE_DUVIDA));
    }
}
