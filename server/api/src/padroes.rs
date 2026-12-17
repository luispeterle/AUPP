//! O que todo espaço de pessoa tem desde que nasce: as categorias da Dinzo (a árvore dela, como o app cria num
//! banco novo, `dinzoDefaultCategories`) e as carteiras que o resto precisa (a padrão, a do dinheiro em papel,
//! a reserva de emergência e a de investir). O servidor confere ao abrir os bancos e cria só o que falta.

use rusqlite::{Connection, OptionalExtension, Transaction};

use crate::bancos::{Bancos, Erro};
use crate::dinzo::categorias_dinzo::{Mae, categoria_da_dinzo};
use crate::dinzo::dinheiro::ICONE_INVESTIR;
use crate::global::GLOBAL;
use crate::historico::registrando;
use crate::metodos::util::inserir;

/// `PreferencesKeys.cashWallet`: o nome da carteira do dinheiro em papel.
const PAPEL: &str = "cashWallet";
/// `PreferencesKeys.totalWallets`: as carteiras do dinheiro de gastar, pelo nome (lista JSON).
const TOTAL: &str = "totalWallets";

/// (nome, tipo, ícone, cor) de cada carteira que todo espaço tem, como o app as mostra.
const CARTEIRA_PADRAO: &str = "Conta corrente";
const DINHEIRO_EM_PAPEL: (&str, i64, &str) = ("Dinheiro em Papel", 62778, "255:46:125:50");
const RESERVA: (&str, i64, &str) = ("Reserva de Emergência", 62675, "255:183:28:28");
const INVESTIR: (&str, i64, &str) = ("Para investir", ICONE_INVESTIR, "255:0:200:83");

/// [garantir] em cada espaço de pessoa (o `global` não tem dinheiro).
pub fn garantir_todos(bancos: &Bancos) -> Result<(), Erro> {
    for espaco in bancos.espacos().into_iter().filter(|e| e != GLOBAL) {
        let criado = bancos.com(&espaco, garantir)?;
        if !criado.is_empty() {
            tracing::info!("Padrões criados em {espaco}: {}", criado.join(", "));
        }
    }
    Ok(())
}

/// Cria o que falta (categorias da Dinzo e carteiras) e devolve o que criou; o que já existe fica como está.
pub fn garantir(con: &mut Connection) -> Result<Vec<String>, Erro> {
    registrando(con, crate::backup::APARELHO, |tx, _| {
        let mut criado = categorias(tx)?;
        criado.extend(carteiras(tx)?);
        Ok(criado)
    })
}

fn categorias(tx: &Transaction) -> Result<Vec<String>, Erro> {
    let mut criado = Vec::new();
    for (nome, tipo, mae, cor) in CATEGORIAS {
        let existe = |n: &str| -> Result<Option<(Option<String>, Option<i64>)>, Erro> {
            Ok(tx
                .query_row("SELECT color, icon FROM categories WHERE name = ?1 AND category_type = ?2", (n, tipo), |r| Ok((r.get(0)?, r.get(1)?)))
                .optional()?)
        };
        if existe(nome)?.is_some() {
            continue;
        }
        let da_mae = match mae {
            Some(m) => existe(m)?,
            None => None,
        };
        let mae = mae.zip(da_mae.as_ref()).map(|(m, (cor, icone))| Mae { nome: m, cor: cor.as_deref(), icone: *icone });
        inserir(tx, "categories", &categoria_da_dinzo(nome, *tipo, mae.as_ref(), *cor), "")?;
        criado.push(format!("categoria {nome}"));
    }
    Ok(criado)
}

/// Só as carteiras do dono do espaço (sem pessoa) e não arquivadas contam.
fn tem(tx: &Transaction, onde: &str) -> Result<bool, Erro> {
    Ok(tx.query_row(&format!("SELECT EXISTS (SELECT 1 FROM wallets WHERE is_archived = 0 AND (person IS NULL OR person = '') AND {onde})"), [], |r| r.get(0))?)
}

fn nova(tx: &Transaction, (nome, icone, cor): (&str, i64, &str), tipo: &str) -> Result<(), Erro> {
    tx.execute(
        "INSERT INTO wallets (name, icon, color, kind, sort_order) VALUES (?1, ?2, ?3, ?4, (SELECT COALESCE(MAX(sort_order), -1) + 1 FROM wallets))",
        (nome, icone, cor, tipo),
    )?;
    Ok(())
}

fn carteiras(tx: &Transaction) -> Result<Vec<String>, Erro> {
    let mut criado = Vec::new();
    if !tem(tx, "is_default = 1")? {
        tx.execute("INSERT INTO wallets (name, is_default, is_predefined, sort_order) VALUES (?1, 1, 1, 0)", [CARTEIRA_PADRAO])?;
        criado.push(CARTEIRA_PADRAO.to_string());
    }
    // A do dinheiro em papel é a marcada (`CashWallet`, pelo nome); sem ela, a que tem o nome, ou uma nova.
    let marcada: Option<String> = tx.query_row("SELECT value FROM space_prefs WHERE key = ?1", [PAPEL], |r| r.get(0)).optional()?.flatten();
    let existe = |nome: &str| tem(tx, &format!("lower(trim(name)) = lower(trim('{}'))", nome.replace('\'', "''")));
    if !matches!(&marcada, Some(n) if !n.trim().is_empty() && existe(n)?) {
        if !existe(DINHEIRO_EM_PAPEL.0)? {
            nova(tx, DINHEIRO_EM_PAPEL, "normal")?;
            criado.push(DINHEIRO_EM_PAPEL.0.to_string());
        }
        tx.execute("INSERT OR REPLACE INTO space_prefs (key, value) VALUES (?1, ?2)", (PAPEL, DINHEIRO_EM_PAPEL.0))?;
    }
    // Nada escolhido para o total (`TotalWallets`): o dinheiro em papel conta junto com a padrão, como dinheiro de
    // gastar; sem isso o orçamento o pede como caixinha.
    let escolhido: Option<String> = tx.query_row("SELECT value FROM space_prefs WHERE key = ?1", [TOTAL], |r| r.get(0)).optional()?.flatten();
    if escolhido.as_deref().is_none_or(|t| serde_json::from_str::<Vec<String>>(t).map_or(true, |l| l.is_empty())) {
        let padrao: String = tx.query_row("SELECT name FROM wallets WHERE is_default = 1 ORDER BY id LIMIT 1", [], |r| r.get(0))?;
        let papel: String = tx.query_row("SELECT value FROM space_prefs WHERE key = ?1", [PAPEL], |r| r.get(0))?;
        let nomes = if padrao.trim().eq_ignore_ascii_case(papel.trim()) { vec![padrao] } else { vec![padrao, papel] };
        tx.execute("INSERT OR REPLACE INTO space_prefs (key, value) VALUES (?1, ?2)", (TOTAL, serde_json::to_string(&nomes).unwrap()))?;
    }
    if !tem(tx, "kind = 'emergency'")? {
        nova(tx, RESERVA, "emergency")?;
        criado.push(RESERVA.0.to_string());
    }
    if !tem(tx, "kind = 'toInvest'")? {
        nova(tx, INVESTIR, "toInvest")?;
        criado.push(INVESTIR.0.to_string());
    }
    Ok(criado)
}

/// A árvore da Dinzo: (nome, tipo, mãe, cor hex). As mães vêm antes das filhas. Igual à do app
/// (`lib/dinzo/dinzo-default-categories.dart`).
const CATEGORIAS: &[(&str, i64, Option<&str>, Option<&str>)] = &[
    ("Alimentação", 0, None, Some("FFA500")),
    ("Cafeteria", 0, Some("Alimentação"), None),
    ("Delivery", 0, Some("Alimentação"), None),
    ("Padaria", 0, Some("Alimentação"), None),
    ("Restaurante", 0, Some("Alimentação"), None),
    ("Assinaturas/Serviços", 0, None, Some("5E8CBF")),
    ("Aplicativos", 0, Some("Assinaturas/Serviços"), None),
    ("Jogos", 0, Some("Assinaturas/Serviços"), None),
    ("Streamings", 0, Some("Assinaturas/Serviços"), None),
    ("Telefone/Celular", 0, Some("Assinaturas/Serviços"), None),
    ("Televisão", 0, Some("Assinaturas/Serviços"), None),
    ("Compras", 0, None, Some("#8E24AA")),
    ("Cuidado Pessoal", 0, None, Some("B0E0E6")),
    ("Cabeleireiro/Barbeiro", 0, Some("Cuidado Pessoal"), None),
    ("Higiene Pessoal", 0, Some("Cuidado Pessoal"), None),
    ("Manicure", 0, Some("Cuidado Pessoal"), None),
    ("Maquiagem", 0, Some("Cuidado Pessoal"), None),
    ("Dívidas/Empréstimos", 0, None, Some("CC0000")),
    ("Cartão de Crédito", 0, Some("Dívidas/Empréstimos"), None),
    ("Cheque Especial", 0, Some("Dívidas/Empréstimos"), None),
    ("Consórcio", 0, Some("Dívidas/Empréstimos"), None),
    ("Empréstimo", 0, Some("Dívidas/Empréstimos"), None),
    ("Empréstimo Consignado", 0, Some("Dívidas/Empréstimos"), None),
    ("Encargos", 0, Some("Dívidas/Empréstimos"), None),
    ("Financiamento", 0, Some("Dívidas/Empréstimos"), None),
    ("Renegociação", 0, Some("Dívidas/Empréstimos"), None),
    ("Educação", 0, None, Some("4A90E2")),
    ("Cursos", 0, Some("Educação"), None),
    ("Escola", 0, Some("Educação"), None),
    ("Faculdade", 0, Some("Educação"), None),
    ("Materiais e Livros", 0, Some("Educação"), None),
    ("Impostos/Taxas", 0, None, Some("6D7B8D")),
    ("Anuidade Cartão", 0, Some("Impostos/Taxas"), None),
    ("Imposto de Renda", 0, Some("Impostos/Taxas"), None),
    ("Tarifa Bancária", 0, Some("Impostos/Taxas"), None),
    ("Tributos", 0, Some("Impostos/Taxas"), None),
    ("Lazer/Hobbies", 0, None, Some("FFA500")),
    ("Bares", 0, Some("Lazer/Hobbies"), None),
    ("Cinema", 0, Some("Lazer/Hobbies"), None),
    ("Esportes", 0, Some("Lazer/Hobbies"), None),
    ("Parques", 0, Some("Lazer/Hobbies"), None),
    ("Shows e Eventos", 0, Some("Lazer/Hobbies"), None),
    ("Teatro", 0, Some("Lazer/Hobbies"), None),
    ("Moradia", 0, None, Some("8B4513")),
    ("Aluguel/Prestação", 0, Some("Moradia"), None),
    ("Condomínio", 0, Some("Moradia"), None),
    ("Diarista", 0, Some("Moradia"), None),
    ("Eletrodomésticos", 0, Some("Moradia"), None),
    ("Gás", 0, Some("Moradia"), None),
    ("IPTU", 0, Some("Moradia"), None),
    ("Internet", 0, Some("Moradia"), None),
    ("Luz", 0, Some("Moradia"), None),
    ("Móveis", 0, Some("Moradia"), None),
    ("Reformas", 0, Some("Moradia"), None),
    ("Seguro Residencial", 0, Some("Moradia"), None),
    ("Água", 0, Some("Moradia"), None),
    ("Outros", 0, None, Some("78909C")),
    ("Presentes/Doações", 0, Some("Outros"), None),
    ("Transferência", 0, Some("Outros"), None),
    ("Outros", 1, None, Some("78909C")),
    ("Presentes/Doações", 1, Some("Outros"), None),
    ("Transferência", 1, Some("Outros"), None),
    ("Pets", 0, None, Some("F0D2A7")),
    ("Acessórios Pet", 0, Some("Pets"), None),
    ("Alimentação Pet", 0, Some("Pets"), None),
    ("Banho/Tosa", 0, Some("Pets"), None),
    ("Medicamentos", 0, Some("Pets"), None),
    ("Veterinário", 0, Some("Pets"), None),
    ("Salário", 1, None, Some("00A300")),
    ("13° Salário", 1, Some("Salário"), None),
    ("Aposentadoria", 1, Some("Salário"), None),
    ("Comissão", 1, Some("Salário"), None),
    ("Férias", 1, Some("Salário"), None),
    ("Hora extra", 1, Some("Salário"), None),
    ("Trabalho", 1, Some("Salário"), None),
    ("Vale alimentação", 1, Some("Salário"), None),
    ("Saúde", 0, None, Some("2ECC71")),
    ("Academia", 0, Some("Saúde"), None),
    ("Consultas", 0, Some("Saúde"), None),
    ("Dentista", 0, Some("Saúde"), None),
    ("Exames", 0, Some("Saúde"), None),
    ("Farmácia", 0, Some("Saúde"), None),
    ("Plano Odontológico", 0, Some("Saúde"), None),
    ("Plano de Saúde", 0, Some("Saúde"), None),
    ("Seguro de Vida", 0, Some("Saúde"), None),
    ("Supermercado", 0, None, Some("66BB6A")),
    ("Transporte", 0, None, Some("4682B4")),
    ("Combustível", 0, Some("Transporte"), None),
    ("Estacionamento", 0, Some("Transporte"), None),
    ("IPVA", 0, Some("Transporte"), None),
    ("Lavação", 0, Some("Transporte"), None),
    ("Licenciamento", 0, Some("Transporte"), None),
    ("Manutenção", 0, Some("Transporte"), None),
    ("Multa", 0, Some("Transporte"), None),
    ("Pedágio", 0, Some("Transporte"), None),
    ("Prestação", 0, Some("Transporte"), None),
    ("Seguro do Carro", 0, Some("Transporte"), None),
    ("Taxi/Uber", 0, Some("Transporte"), None),
    ("Transporte Público", 0, Some("Transporte"), None),
    ("Vestuário", 0, None, Some("D2B48C")),
    ("Acessórios", 0, Some("Vestuário"), None),
    ("Calçados", 0, Some("Vestuário"), None),
    ("Roupas", 0, Some("Vestuário"), None),
    ("Viagens", 0, None, Some("5DADE2")),
    ("Hotel", 0, Some("Viagens"), None),
    ("Passagem", 0, Some("Viagens"), None),
    ("Passeio", 0, Some("Viagens"), None),
    ("Sem categoria", 0, None, Some("#607D8B")),
    ("Sem categoria", 1, None, Some("#607D8B")),
    ("Rendimentos", 1, None, Some("#607D8B")),
    ("Ajuste de saldo", 0, None, Some("#607D8B")),
];

#[cfg(test)]
mod testes {
    use super::*;
    use crate::metodos::teste::{banco, contar};

    fn carteiras(con: &Connection) -> Vec<(String, String, bool)> {
        let mut st = con.prepare("SELECT name, kind, is_default FROM wallets WHERE is_archived = 0 ORDER BY id").unwrap();
        st.query_map([], |r| Ok((r.get(0)?, r.get(1)?, r.get::<_, i64>(2)? == 1))).unwrap().map(Result::unwrap).collect()
    }

    #[test]
    fn espaco_vazio_ganha_categorias_e_carteiras() {
        let (_d, mut con) = banco();
        garantir(&mut con).unwrap();
        assert_eq!(contar(&con, "categories"), CATEGORIAS.len() as i64);
        assert_eq!(
            carteiras(&con),
            vec![
                ("Conta corrente".into(), "normal".into(), true),
                ("Dinheiro em Papel".into(), "normal".into(), false),
                ("Reserva de Emergência".into(), "emergency".into(), false),
                ("Para investir".into(), "toInvest".into(), false),
            ]
        );
        // A do dinheiro em papel fica marcada (`CashWallet`).
        assert_eq!(con.query_row("SELECT value FROM space_prefs WHERE key = 'cashWallet'", [], |r| r.get::<_, String>(0)).unwrap(), "Dinheiro em Papel");
        // O dinheiro em papel é de gastar, como a carteira padrão: não é caixinha.
        assert_eq!(total(&con).as_deref(), Some(r#"["Conta corrente","Dinheiro em Papel"]"#));
        let mae: String = con
            .query_row("SELECT color FROM categories WHERE name = 'Alimentação' AND category_type = 0", [], |r| r.get(0))
            .unwrap();
        let (filha, de): (String, String) = con
            .query_row("SELECT color, parent_name FROM categories WHERE name = 'Padaria' AND category_type = 0", [], |r| Ok((r.get(0)?, r.get(1)?)))
            .unwrap();
        assert_eq!(de, "Alimentação");
        assert_ne!(filha, mae, "a filha num tom da mãe");
        assert!(contar(&con, "change_log") > 0, "os aparelhos veem no histórico");
    }

    #[test]
    fn de_novo_nada_muda_e_o_que_ja_existe_fica() {
        let (_d, mut con) = banco();
        con.execute_batch(
            "INSERT INTO wallets (name, is_default, kind) VALUES ('Carteira de Bia', 1, 'normal');
             INSERT INTO wallets (name, kind) VALUES ('Trocados', 'normal');
             INSERT INTO wallets (name, kind) VALUES ('Investir', 'toInvest');
             INSERT INTO space_prefs (key, value) VALUES ('cashWallet', 'Trocados');
             INSERT INTO categories (name, color, icon, category_type) VALUES ('Padaria', '255:1:2:3', 7, 0);",
        )
        .unwrap();
        garantir(&mut con).unwrap();
        assert_eq!(
            carteiras(&con),
            vec![
                ("Carteira de Bia".into(), "normal".into(), true),
                ("Trocados".into(), "normal".into(), false),
                ("Investir".into(), "toInvest".into(), false),
                ("Reserva de Emergência".into(), "emergency".into(), false),
            ]
        );
        assert_eq!(total(&con).as_deref(), Some(r#"["Carteira de Bia","Trocados"]"#));
        let cor: String = con.query_row("SELECT color FROM categories WHERE name = 'Padaria' AND category_type = 0", [], |r| r.get(0)).unwrap();
        assert_eq!(cor, "255:1:2:3");
        let antes = contar(&con, "change_log");
        assert!(garantir(&mut con).unwrap().is_empty());
        assert_eq!(contar(&con, "change_log"), antes);
        assert_eq!(contar(&con, "categories"), CATEGORIAS.len() as i64);
    }

    fn total(con: &Connection) -> Option<String> {
        con.query_row("SELECT value FROM space_prefs WHERE key = 'totalWallets'", [], |r| r.get(0)).optional().unwrap()
    }

    #[test]
    fn a_escolha_do_total_que_ja_existe_fica() {
        let (_d, mut con) = banco();
        con.execute("INSERT INTO space_prefs (key, value) VALUES ('totalWallets', '[\"Só Esta\"]')", []).unwrap();
        garantir(&mut con).unwrap();
        assert_eq!(total(&con).as_deref(), Some(r#"["Só Esta"]"#));
    }

    #[test]
    fn papel_marcado_que_sumiu_ganha_um_novo() {
        let (_d, mut con) = banco();
        con.execute("INSERT INTO space_prefs (key, value) VALUES ('cashWallet', 'Sumiu')", []).unwrap();
        garantir(&mut con).unwrap();
        assert!(carteiras(&con).iter().any(|c| c.0 == "Dinheiro em Papel"));
    }

    #[test]
    fn a_lista_e_a_mesma_do_app() {
        let dart = std::fs::read_to_string(concat!(env!("CARGO_MANIFEST_DIR"), "/../../lib/dinzo/dinzo-default-categories.dart")).unwrap();
        let do_app: Vec<String> = dart
            .lines()
            .filter_map(|l| l.trim().strip_prefix("_DefaultCategory("))
            .map(|l| l.trim_end_matches("),").replace('\'', ""))
            .collect();
        let daqui: Vec<String> = CATEGORIAS
            .iter()
            .map(|(n, t, m, c)| format!("{n}, {}, {}, {}", *t == 1, m.unwrap_or("null"), c.unwrap_or("null")))
            .collect();
        assert_eq!(daqui, do_app);
    }
}
