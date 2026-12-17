//! Os testes de `test/dinzo/dinzo_sync_engine_test.dart`, com os mesmos nomes, dados e expectativas.

use std::collections::HashMap;

use chrono::NaiveDate;

use super::config::{Config, RegraDaLoja};
use super::modelos::{Categoria, Conta, Transacao};
use super::motor::*;

pub const LIVRE: i64 = 1;
pub const CAIXINHA_CARRO: i64 = 4;

pub fn conta(id: &str, tipo: &str, titulo: &str) -> Conta {
    Conta {
        id: id.into(),
        tipo: tipo.into(),
        titulo: titulo.into(),
        ..Default::default()
    }
}

pub fn contas() -> Vec<Conta> {
    vec![conta("card", "CREDIT", "Cartão"), conta("pf", "BANK", "Conta PF"), conta("pj", "BANK", "Conta PJ")]
}

pub fn categoria(id: &str, titulo: &str, pai: Option<&str>) -> Categoria {
    Categoria {
        id: id.into(),
        titulo: titulo.into(),
        pai: pai.map(str::to_string),
        cor: None,
    }
}

pub fn categorias() -> Vec<Categoria> {
    vec![
        categoria("moradia", "Moradia", None),
        categoria("luz", "Luz", Some("moradia")),
        categoria("super", "Supermercado", None),
        categoria("trabalho", "Trabalho", None),
        categoria("invest", "Investimentos", None),
        categoria("proventos", "Proventos", Some("invest")),
        categoria("juros", "Juros", Some("invest")),
    ]
}

/// `tx(...)` do teste do Dart: os mesmos valores padrão.
pub struct Tx {
    pub id: &'static str,
    pub date: &'static str,
    pub kind: &'static str,
    pub amount: f64,
    pub description: String,
    pub account: &'static str,
    pub category: Option<&'static str>,
    pub current: Option<i64>,
    pub total: Option<i64>,
    pub hidden: bool,
    pub projected: bool,
}

impl Default for Tx {
    fn default() -> Tx {
        Tx {
            id: "",
            date: "2026-10-05",
            kind: "DEBIT",
            amount: 10.0,
            description: "LOJA".into(),
            account: "card",
            category: None,
            current: None,
            total: None,
            hidden: false,
            projected: false,
        }
    }
}

impl Tx {
    pub fn t(self) -> Transacao {
        Transacao {
            id: self.id.into(),
            data: self.date.into(),
            tipo: self.kind.into(),
            status: "POSTED".into(),
            valor: self.amount,
            descricao: self.description,
            conta: self.account.into(),
            categoria: self.category.map(str::to_string),
            parcela_atual: self.current,
            parcelas: self.total,
            escondida: self.hidden,
            projetada: self.projected,
            ..Default::default()
        }
    }
}

pub fn tx(id: &'static str) -> Transacao {
    Tx { id, ..Default::default() }.t()
}

pub fn config() -> Config {
    Config {
        inicio: NaiveDate::from_ymd_opt(2026, 10, 1).unwrap(),
        meus_documentos: vec!["Fulano de Tal".into(), "12.345.678".into()],
        mapa_de_categorias: HashMap::from([
            (Config::chave_da_categoria("moradia", DESPESA), "Custos de Moradia".into()),
            (Config::chave_da_categoria("super", DESPESA), "Mercado".into()),
            (Config::chave_da_categoria("trabalho", RECEITA), "Salário".into()),
        ]),
        ..Config::default()
    }
}

pub fn motor(c: Option<Config>) -> Motor {
    Motor::novo(c.unwrap_or_else(config), contas(), categorias(), Some(LIVRE))
}

pub fn de() -> NaiveDate {
    NaiveDate::from_ymd_opt(2026, 9, 1).unwrap()
}

pub fn ate() -> NaiveDate {
    NaiveDate::from_ymd_opt(2026, 10, 31).unwrap()
}

pub fn plano(txs: &[Transacao], ligados: &[Registro], c: Option<Config>) -> Plano {
    motor(c).plano(txs, ligados, de(), ate())
}

/// `imported`: o lançamento como a aplicação grava, com as escolhas da tela em [aplicado].
pub fn importado(t: &Transacao, aplicado: Option<Retrato>, c: Option<Config>) -> Registro {
    let mut m = motor(c);
    // O motor de um lote só com esta transação, como o `engine(c).sourceFor(t)` do Dart.
    m.plano(std::slice::from_ref(t), &[], de(), ate());
    let origem = m.origem_de(t);
    let a = aplicado.unwrap_or_else(|| origem.clone());
    Registro {
        id: t.id.bytes().fold(7i64, |h, b| h.wrapping_mul(31).wrapping_add(b as i64)),
        titulo: Some(a.titulo.clone()),
        valor: Some(a.valor),
        data: a.data.replace('-', ""),
        categoria: a.categoria.clone(),
        tipo_categoria: a.categoria.as_ref().map(|_| if a.valor < 0.0 { DESPESA } else { RECEITA }),
        carteira: a.carteira,
        tags: a.tags.clone(),
        dinzo_id: Some(t.id.clone()),
        retrato: Some(Vinculo { origem, aplicado: a, sumiu: None }.texto()),
        ..Default::default()
    }
}

pub fn com_mudancas(s: &Retrato, titulo: Option<&str>, valor: Option<f64>, categoria: Option<&str>, carteira: Option<i64>) -> Retrato {
    Retrato {
        titulo: titulo.map(str::to_string).unwrap_or_else(|| s.titulo.clone()),
        valor: valor.unwrap_or(s.valor),
        categoria: categoria.map(str::to_string).or_else(|| s.categoria.clone()),
        carteira: carteira.or(s.carteira),
        final_cartao: None,
        ..s.clone()
    }
}

fn por_id(p: &Plano) -> HashMap<String, Item> {
    p.itens.iter().filter_map(|i| Some((i.transacao.as_ref()?.id.clone(), i.clone()))).collect()
}

fn criados(p: &Plano) -> Vec<&Item> {
    p.do_tipo(Tipo::Criar).collect()
}

// what gets imported

#[test]
fn installment_1_n_becomes_one_record_with_the_full_amount() {
    let p = plano(
        &[Tx {
            id: "a",
            amount: 163.08,
            current: Some(1),
            total: Some(10),
            ..Default::default()
        }
        .t()],
        &[],
        None,
    );
    let item = criados(&p)[0];
    assert_eq!(item.desejado.as_ref().unwrap().valor, -1630.80);
    assert_eq!(item.desejado.as_ref().unwrap().data, "2026-10-05");
    assert!(item.descricao.as_ref().unwrap().contains("10x de 163,08"));
}

#[test]
fn a_later_installment_gives_the_exact_total_of_the_purchase() {
    let p = plano(
        &[
            Tx {
                id: "a",
                date: "2026-10-05",
                amount: 27.03,
                current: Some(1),
                total: Some(12),
                ..Default::default()
            }
            .t(),
            Tx {
                id: "a2",
                date: "2026-11-05",
                amount: 26.99,
                current: Some(2),
                total: Some(12),
                ..Default::default()
            }
            .t(),
        ],
        &[],
        None,
    );
    assert_eq!(criados(&p)[0].desejado.as_ref().unwrap().valor, -323.92);
}

#[test]
fn without_a_later_installment_the_total_is_estimated() {
    let p = plano(
        &[Tx {
            id: "a",
            amount: 27.03,
            current: Some(1),
            total: Some(12),
            ..Default::default()
        }
        .t()],
        &[],
        None,
    );
    assert_eq!(criados(&p)[0].desejado.as_ref().unwrap().valor, -324.36);
}

#[test]
fn the_exact_total_updates_a_record_imported_with_the_estimate() {
    let primeira = Tx {
        id: "a",
        amount: 27.03,
        current: Some(1),
        total: Some(12),
        ..Default::default()
    }
    .t();
    let p = plano(
        &[
            primeira.clone(),
            Tx {
                id: "a2",
                date: "2026-10-30",
                amount: 26.99,
                current: Some(2),
                total: Some(12),
                ..Default::default()
            }
            .t(),
        ],
        &[importado(&primeira, None, None)],
        None,
    );
    let item = &por_id(&p)["a"];
    assert_eq!(item.tipo, Tipo::Atualizar);
    assert_eq!(item.desejado.as_ref().unwrap().valor, -323.92);
}

#[test]
fn installments_of_other_purchases_are_not_mixed_in() {
    let p = plano(
        &[
            Tx {
                id: "a",
                amount: 57.16,
                current: Some(1),
                total: Some(6),
                ..Default::default()
            }
            .t(),
            Tx {
                id: "x",
                description: "OUTRA".into(),
                amount: 57.12,
                current: Some(2),
                total: Some(6),
                date: "2026-11-05",
                ..Default::default()
            }
            .t(),
            Tx {
                id: "y",
                account: "pf",
                amount: 57.12,
                current: Some(2),
                total: Some(6),
                date: "2026-11-05",
                ..Default::default()
            }
            .t(),
            Tx {
                id: "z",
                amount: 57.12,
                current: Some(2),
                total: Some(3),
                date: "2026-11-05",
                ..Default::default()
            }
            .t(),
            Tx {
                id: "w",
                amount: 50.0,
                current: Some(2),
                total: Some(6),
                date: "2026-11-05",
                ..Default::default()
            }
            .t(),
        ],
        &[],
        None,
    );
    assert_eq!(por_id(&p)["a"].desejado.as_ref().unwrap().valor, -342.96);
}

#[test]
fn interest_charged_on_a_card_is_an_expense_not_an_investment() {
    let p = plano(
        &[Tx {
            id: "j",
            category: Some("juros"),
            amount: 7.44,
            description: "Juros de dívida encerrada".into(),
            ..Default::default()
        }
        .t()],
        &[],
        None,
    );
    assert_eq!(p.itens[0].tipo, Tipo::Criar);
    assert_eq!(p.itens[0].desejado.as_ref().unwrap().valor, -7.44);
}

#[test]
fn installments_2_n_never_create_records() {
    let p = plano(
        &[Tx {
            id: "b",
            current: Some(3),
            total: Some(10),
            ..Default::default()
        }
        .t()],
        &[],
        None,
    );
    assert!(criados(&p).is_empty());
    assert_eq!(p.itens[0].motivo, Some(Motivo::ParcelaSeguinte));
}

#[test]
fn transactions_before_the_start_date_are_left_out_entirely() {
    let p = plano(
        &[Tx {
            id: "c",
            date: "2026-09-30",
            current: Some(1),
            total: Some(12),
            ..Default::default()
        }
        .t()],
        &[],
        None,
    );
    assert!(p.itens.is_empty());
}

#[test]
fn projections_are_left_out_entirely() {
    assert!(plano(&[Tx { id: "d", projected: true, ..Default::default() }.t()], &[], None).itens.is_empty());
}

#[test]
fn hidden_transactions_are_skipped() {
    let p = plano(
        &[Tx {
            id: "e",
            hidden: true,
            description: "Aplicação RDB".into(),
            ..Default::default()
        }
        .t()],
        &[],
        None,
    );
    assert_eq!(p.itens[0].motivo, Some(Motivo::Escondida));
}

#[test]
fn transfers_to_and_from_the_user_come_in_marked_a_bill_is_left_out() {
    let p = plano(
        &[
            Tx {
                id: "f",
                account: "pj",
                description: "Transferência enviada pelo Pix|Fulano de Tal".into(),
                ..Default::default()
            }
            .t(),
            Tx {
                id: "g",
                account: "pf",
                kind: "CREDIT",
                description: "Transferência Recebida|12.345.678 FULANO".into(),
                ..Default::default()
            }
            .t(),
            Tx {
                id: "h",
                account: "pf",
                description: "Pagamento efetuado|BANCO C6 S.A.".into(),
                ..Default::default()
            }
            .t(),
        ],
        &[],
        None,
    );
    let i = por_id(&p);
    for id in ["f", "g"] {
        assert_eq!(i[id].tipo, Tipo::Criar);
        assert!(i[id].origem.as_ref().unwrap().tags.contains(&ENTRE_CONTAS.to_string()), "{id}");
    }
    assert_eq!(i["h"].motivo, Some(Motivo::EntreContas));
}

#[test]
fn a_refund_follows_the_debit_it_undoes() {
    let enviada = "Transferência enviada Fulano de Tal";
    let p = plano(
        &[
            Tx {
                id: "out",
                account: "pf",
                amount: 31.36,
                hidden: true,
                description: enviada.into(),
                ..Default::default()
            }
            .t(),
            Tx {
                id: "back",
                account: "pf",
                kind: "CREDIT",
                amount: 31.36,
                date: "2026-10-06",
                description: format!("Reembolso de {enviada}"),
                ..Default::default()
            }
            .t(),
            Tx {
                id: "pix",
                account: "pf",
                amount: 20.0,
                description: "Pix enviado Beltrano".into(),
                ..Default::default()
            }
            .t(),
            Tx {
                id: "pixBack",
                account: "pf",
                kind: "CREDIT",
                amount: 20.0,
                description: "Estorno de Pix enviado Beltrano".into(),
                ..Default::default()
            }
            .t(),
            Tx {
                id: "other",
                account: "pf",
                kind: "CREDIT",
                amount: 5.0,
                description: "Estorno de compra".into(),
                ..Default::default()
            }
            .t(),
        ],
        &[],
        None,
    );
    let i = por_id(&p);
    assert_eq!(i["back"].motivo, Some(Motivo::Escondida));
    assert_eq!(i["pixBack"].tipo, Tipo::Criar);
    assert_eq!(i["other"].tipo, Tipo::Criar);
}

#[test]
fn a_refund_of_an_own_transfer_comes_in_marked() {
    let p = plano(
        &[Tx {
            id: "back",
            account: "pf",
            kind: "CREDIT",
            description: "Reembolso de transferência enviada Fulano de Tal".into(),
            ..Default::default()
        }
        .t()],
        &[],
        None,
    );
    assert!(p.itens[0].origem.as_ref().unwrap().tags.contains(&ENTRE_CONTAS.to_string()));
}

#[test]
fn a_card_bill_paid_from_a_bank_account_is_internal_on_both_sides() {
    let p = plano(
        &[
            Tx {
                id: "pay",
                account: "pf",
                amount: 5628.89,
                description: "C6 BANK".into(),
                date: "2026-10-08",
                ..Default::default()
            }
            .t(),
            Tx {
                id: "inc",
                account: "card",
                kind: "CREDIT",
                amount: 5628.89,
                description: "Inclusao de Pagamento Ciclo Corrente".into(),
                ..Default::default()
            }
            .t(),
        ],
        &[],
        None,
    );
    assert!(p.itens.iter().all(|i| i.motivo == Some(Motivo::EntreContas)));
}

#[test]
fn a_refund_on_the_card_is_still_imported() {
    let p = plano(
        &[Tx {
            id: "ref",
            account: "card",
            kind: "CREDIT",
            amount: 81.54,
            description: "Refund".into(),
            ..Default::default()
        }
        .t()],
        &[],
        None,
    );
    assert_eq!(criados(&p).len(), 1);
}

#[test]
fn investment_moves_and_yield_are_left_to_the_free_wallet_adjustment() {
    let p = plano(
        &[
            Tx {
                id: "y1",
                account: "pf",
                kind: "CREDIT",
                amount: 0.29,
                description: "Rendimentos".into(),
                category: Some("proventos"),
                ..Default::default()
            }
            .t(),
            Tx {
                id: "y2",
                account: "pf",
                kind: "CREDIT",
                amount: 5235.45,
                description: "Valor recebido de Investimentos".into(),
                ..Default::default()
            }
            .t(),
            Tx {
                id: "y3",
                account: "pf",
                amount: 52.98,
                description: "Valor transferido para Investimentos".into(),
                ..Default::default()
            }
            .t(),
            Tx {
                id: "y4",
                account: "pf",
                amount: 2714.79,
                description: "Compra de Renda Variável".into(),
                category: Some("super"),
                ..Default::default()
            }
            .t(),
        ],
        &[],
        None,
    );
    assert!(p.itens.iter().all(|i| i.motivo == Some(Motivo::Investimento)));
}

#[test]
fn cashback_is_income_not_an_investment_move() {
    let p = plano(
        &[Tx {
            id: "cb",
            account: "pf",
            kind: "CREDIT",
            amount: 1.04,
            description: "Resgate de Cashback".into(),
            ..Default::default()
        }
        .t()],
        &[],
        None,
    );
    assert_eq!(criados(&p).len(), 1);
}

#[test]
fn a_name_only_matches_when_it_opens_the_counterparty() {
    let mut c = config();
    c.meus_documentos.push("Maria Souza".into());
    let p = plano(
        &[
            Tx {
                id: "self",
                account: "pf",
                kind: "CREDIT",
                description: "Transferência enviada pelo Pix|Maria Souza".into(),
                ..Default::default()
            }
            .t(),
            Tx {
                id: "dad",
                account: "pf",
                kind: "CREDIT",
                description: "Transferência Recebida|JOSE MARIA SOUZA".into(),
                ..Default::default()
            }
            .t(),
            Tx {
                id: "doc",
                account: "pf",
                kind: "CREDIT",
                description: "Pix recebido de 12.345.678 OUTRO NOME".into(),
                ..Default::default()
            }
            .t(),
        ],
        &[],
        Some(c),
    );
    let i = por_id(&p);
    let propria = |id: &str| i[id].origem.as_ref().unwrap().tags.contains(&ENTRE_CONTAS.to_string());
    assert!(propria("self"));
    assert!(!propria("dad"));
    assert!(propria("doc"));
}

#[test]
fn a_pix_to_someone_else_is_a_normal_expense() {
    let p = plano(
        &[Tx {
            id: "i",
            account: "pf",
            description: "Pix enviado Outra Pessoa".into(),
            ..Default::default()
        }
        .t()],
        &[],
        None,
    );
    assert_eq!(criados(&p).len(), 1);
}

#[test]
fn user_ignored_transactions_are_skipped() {
    let mut c = config();
    c.ignoradas.insert("j".into());
    let p = plano(&[tx("j")], &[], Some(c));
    assert_eq!(p.itens[0].motivo, Some(Motivo::IgnoradaPelaPessoa));
}

// how records look

fn renomeada(original: &str) -> Transacao {
    Transacao {
        id: "r".into(),
        data: "2026-10-05".into(),
        tipo: "DEBIT".into(),
        valor: 68.0,
        descricao: "Sorveteria".into(),
        descricao_original: Some(original.into()),
        conta: "card".into(),
        ..Default::default()
    }
}

#[test]
fn the_notes_keep_what_the_bank_wrote_even_when_renamed() {
    let p = plano(&[renomeada("Compra a Vista   sem Juros MasterCard")], &[], None);
    let item = criados(&p)[0];
    assert_eq!(item.desejado.as_ref().unwrap().titulo, "Sorveteria");
    assert_eq!(item.descricao.as_deref(), Some("No banco: Compra a Vista sem Juros MasterCard"));
}

#[test]
fn the_bank_name_comes_after_installments_also_when_not_renamed() {
    let p = plano(
        &[Tx {
            id: "a",
            amount: 163.08,
            current: Some(1),
            total: Some(10),
            ..Default::default()
        }
        .t()],
        &[],
        None,
    );
    assert_eq!(criados(&p)[0].descricao.as_deref(), Some("Parcelado em 10x de 163,08\nNo banco: LOJA"));
}

#[test]
fn the_bank_line_joins_the_notes_without_touching_the_rest() {
    let t = renomeada("MERCADO CENTRO");
    assert_eq!(notas_com_banco(Some("Era o mercado"), &t, None).as_deref(), Some("Era o mercado\nNo banco: MERCADO CENTRO"));
    assert_eq!(
        notas_com_banco(Some("Era o mercado\nNo banco: Compra a Vista\nlinha minha"), &t, None).as_deref(),
        Some("Era o mercado\nNo banco: MERCADO CENTRO\nlinha minha")
    );
    assert_eq!(notas_com_banco(Some("No banco: MERCADO CENTRO"), &t, None).as_deref(), Some("No banco: MERCADO CENTRO"));
}

#[test]
fn the_card_used_goes_in_the_notes_below_the_bank_line() {
    let t = Transacao::de(
        &serde_json::json!({"id": "c", "date": "2026-10-05", "type": "DEBIT", "amount": 20, "description": "LOJA", "account_id": "card", "card_number": "4321"}),
    );
    assert_eq!(criados(&plano(std::slice::from_ref(&t), &[], None))[0].descricao.as_deref(), Some("No banco: LOJA\nCartão final 4321"));
    assert_eq!(notas_com_banco(Some("minha nota\nNo banco: LOJA"), &t, None).as_deref(), Some("minha nota\nNo banco: LOJA\nCartão final 4321"));
    assert_eq!(
        notas_com_banco(Some("No banco: LOJA\nCartão final 1111\nminha nota"), &t, None).as_deref(),
        Some("No banco: LOJA\nCartão final 4321\nminha nota")
    );
    assert_eq!(criados(&plano(&[tx("p")], &[], None))[0].descricao.as_deref(), Some("No banco: LOJA"));
}

fn nomeada(descricao: &str, original: &str) -> Transacao {
    Transacao {
        id: "n".into(),
        descricao: descricao.into(),
        descricao_original: Some(original.into()),
        ..renomeada("")
    }
}

fn titulo_de(t: Transacao) -> String {
    criados(&plano(&[t], &[], None))[0].desejado.as_ref().unwrap().titulo.clone()
}

#[test]
fn titles_come_in_title_case() {
    assert_eq!(titulo_de(nomeada("PAÇOCA DE GOIABA", "PACOCA")), "Paçoca de Goiaba");
    assert_eq!(titulo_de(nomeada("iof de compra internacional", "IOF")), "IOF de Compra Internacional");
}

#[test]
fn the_installment_leaves_the_name_of_a_purchase_that_comes_whole() {
    let parcelada = Transacao {
        parcelas: Some(2),
        parcela_atual: Some(1),
        ..nomeada("VIDRACARIA 1/2", "VIDRACARIA 1/2")
    };
    assert_eq!(titulo_de(parcelada), "Vidracaria");
    // Sem parcelas, um número com barra é do nome.
    assert_eq!(titulo_de(nomeada("Cpap 10/12", "CPAP")), "CPAP 10/12");
}

#[test]
fn the_payment_processor_leaves_the_name() {
    for (banco, titulo) in [
        ("MP *NUVEMSHOP", "Nuvemshop"),
        ("Ec *Nuvemshop", "Nuvemshop"),
        ("Jim.Com* Loja Bela Co", "Loja Bela Co"),
        ("Asa*Sistema Exemplo", "Sistema Exemplo"),
        ("Paygo*Casa dos Manequins", "Casa dos Manequins"),
        ("Pg *Curso de Vendas", "Curso de Vendas"),
        ("Kiwify*Cursoapp", "Cursoapp"),
        ("Infpay* 12345678 Fulano", "Fulano"),
        ("12.345.678 Fulana de Tal", "Fulana de Tal"),
        ("99 Taxi", "99 Taxi"),
        ("Zp*loja de Modas", "Loja de Modas"),
        ("Ebn *Canva01234", "Canva"),
        ("Claro Flex*Claro Flex", "Claro Flex"),
        ("Facebk *1a2b3c4d82", "Anúncio Facebook"),
        ("FACEBK* 9Z8Y7X6W82", "Anúncio Facebook"),
    ] {
        assert_eq!(titulo_de(nomeada(banco, banco)), titulo, "{banco}");
    }
}

#[test]
fn tiktok_shop_leaves_the_title_like_the_other_stores() {
    assert_eq!(titulo_de(nomeada("Tiktok Shop *Lojinha", "Tiktok Shop *Lojinha")), "Lojinha");
    assert_eq!(titulo_de(nomeada("Dl*Tiktok Shop H", "Dl*Tiktok Shop H")), "TikTok Shop");
    assert_eq!(titulo_de(nomeada("Ebn*Tiktok Sh", "Ebn*Tiktok Sh")), "TikTok Shop");
    // Um nome dado com TikTok fica inteiro: só a loja "TikTok Shop" sai.
    let bytedance = "Transferência Recebida|Bytedance Brasil Tecnologia LTDA.";
    assert_eq!(titulo_de(nomeada("TikTok Comissão", bytedance)), "TikTok Comissão");
    assert_eq!(titulo_de(nomeada("Shop Pro TikTok", "Htm*Shopprotiktok")), "Shop Pro TikTok");
}

#[test]
fn the_store_leaves_the_title_when_the_bank_names_it() {
    assert_eq!(titulo_de(nomeada("Shopee - Cabide", "Shopee *Realcabides")), "Cabide");
    assert_eq!(titulo_de(nomeada("Shopee - Fonte 650w", "Pagamento com Pix MAREE INSTITUICAO DE PAGAMENTO LTDA")), "Fonte 650w");
    assert_eq!(titulo_de(nomeada("Mercado Livre - Maycom", "MERCADOLIVRE*MAYCOM")), "Maycom");
    assert_eq!(titulo_de(nomeada("Reembolso Amazon", "AMAZON BR")), "Reembolso");
}

#[test]
fn the_store_stays_when_the_bank_does_not_name_it_or_is_all_there_is() {
    assert_eq!(titulo_de(nomeada("Shopee Agulha", "PIX FULANO DE TAL")), "Shopee Agulha");
    assert_eq!(titulo_de(nomeada("Mercado Livre", "Mercadolivre*Mercadol")), "Mercado Livre");
}

#[test]
fn nubank_kind_counterparty_keeps_the_counterparty_as_title() {
    assert_eq!(titulo_limpo("Transferência enviada pelo Pix|CERSUL - COOPE"), "CERSUL - COOPE");
    assert_eq!(titulo_limpo("POSTO   ROMANO  LTDA"), "POSTO ROMANO LTDA");
}

#[test]
fn credits_are_positive_income_debits_negative_expenses() {
    let p = plano(
        &[Tx {
            id: "k",
            account: "pj",
            kind: "CREDIT",
            amount: 9000.0,
            category: Some("trabalho"),
            ..Default::default()
        }
        .t()],
        &[],
        None,
    );
    let item = criados(&p)[0];
    assert_eq!(item.desejado.as_ref().unwrap().valor, 9000.0);
    assert_eq!(item.tipo_categoria, Some(RECEITA));
    assert_eq!(item.desejado.as_ref().unwrap().categoria.as_deref(), Some("Salário"));
}

#[test]
fn a_mapped_parent_category_covers_its_subcategories() {
    let p = plano(
        &[Tx {
            id: "l",
            category: Some("luz"),
            ..Default::default()
        }
        .t()],
        &[],
        None,
    );
    assert_eq!(p.itens[0].desejado.as_ref().unwrap().categoria.as_deref(), Some("Custos de Moradia"));
}

#[test]
fn the_record_gets_the_dinzo_subcategory_aupp_knows_its_parent() {
    let c = Config {
        inicio: NaiveDate::from_ymd_opt(2026, 10, 1).unwrap(),
        ..Config::default()
    };
    let mut m = motor(Some(c));
    let p = m.plano(
        &[Tx {
            id: "m",
            category: Some("luz"),
            ..Default::default()
        }
        .t()],
        &[],
        de(),
        ate(),
    );
    assert_eq!(p.itens[0].desejado.as_ref().unwrap().categoria.as_deref(), Some("Luz"));
    assert_eq!(m.titulos_dos_pais()["Luz"], "Moradia");
}

#[test]
fn tags_tell_the_bank_and_how_the_money_moved() {
    let com_banco = |id: &str, tipo: &str, titulo: &str, banco: &str| Conta {
        banco: Some(banco.into()),
        ..conta(id, tipo, titulo)
    };
    let mut m = Motor::novo(
        config(),
        vec![
            com_banco("c6card", "CREDIT", "BANDEIRADO", "C6 Bank"),
            com_banco("c6", "BANK", "C6 BANK", "C6 Bank"),
            com_banco("nupj", "BANK", "Nu", "Nubank Empresas"),
            com_banco("mp", "BANK", "MP", "Mercado Pago"),
        ],
        categorias(),
        Some(LIVRE),
    );
    m.plano(&[], &[], de(), ate());
    let tags = |conta: &'static str, d: &str, tipo: &'static str| {
        m.tags_sincronizadas(
            &Tx {
                id: "x",
                account: conta,
                description: d.into(),
                kind: tipo,
                ..Default::default()
            }
            .t(),
        )
    };
    assert_eq!(tags("c6card", "POSTO ROMANO", "DEBIT"), ["C6", "Crédito"]);
    assert_eq!(tags("nupj", "Transferência enviada pelo Pix|CERSUL", "DEBIT"), ["Nubank PJ", "Pix"]);
    assert_eq!(tags("mp", "Pagamento de conta LOJAS", "DEBIT"), ["Boleto", "Mercado Pago"]);
    assert_eq!(tags("nupj", "Transferência Recebida|LOJAS EXEMPLO", "DEBIT"), ["Nubank PJ", "Transferência"]);
    assert_eq!(tags("c6", "CLINICA DR. SALVARO", "DEBIT"), ["C6", "Pix"]);
    assert_eq!(tags("c6", "LOJA EXEMPLO*LOJA EXE CAMPINAS      BRA", "DEBIT"), ["C6", "Débito"]);
    assert_eq!(tags("c6", "ABC1D23-VIA SUL  BR101 357 NORTE TRES CA", "DEBIT"), ["C6", "Débito"]);
    assert_eq!(tags("c6", "C6TAG PEDAGIO", "DEBIT"), ["C6", "Débito"]);
    assert_eq!(tags("c6", "CDB C6 LIM. GARANT.", "DEBIT"), ["C6"]);
    assert_eq!(tags("mp", "Pagamento Mercado Livre", "DEBIT"), ["Débito", "Mercado Pago"]);
    assert_eq!(tags("nupj", "Resgate de Cashback", "CREDIT"), ["Nubank PJ"]);
    assert_eq!(tags("c6", "MARIA EXEMPLO", "CREDIT"), ["C6", "Pix"]);
}

#[test]
fn a_bank_method_change_in_dinzo_updates_the_tags() {
    let r = importado(&tx("tg"), None, None);
    let p = plano(&[Tx { id: "tg", account: "pf", ..Default::default() }.t()], &[r], None);
    assert_eq!(p.itens[0].tipo, Tipo::Atualizar);
    assert!(!p.itens[0].desejado.as_ref().unwrap().tags.contains(&"Crédito".to_string()));
}

#[test]
fn transactions_dinzo_has_not_categorised_go_to_sem_categoria() {
    assert_eq!(plano(&[tx("m2")], &[], None).itens[0].desejado.as_ref().unwrap().categoria.as_deref(), Some(SEM_CATEGORIA));
}

#[test]
fn a_merchant_rule_wins_over_the_category_map_wallet_included() {
    let mut c = config();
    c.regras_das_lojas.insert(
        "oficina".into(),
        RegraDaLoja {
            categoria: Some("Despesas Carro".into()),
            carteira: Some(CAIXINHA_CARRO),
        },
    );
    let p = plano(
        &[Tx {
            id: "n",
            description: "OFICINA 123".into(),
            category: Some("super"),
            ..Default::default()
        }
        .t()],
        &[],
        Some(c),
    );
    let d = p.itens[0].desejado.as_ref().unwrap();
    assert_eq!(d.categoria.as_deref(), Some("Despesas Carro"));
    assert_eq!(d.carteira, Some(CAIXINHA_CARRO));
}

#[test]
fn new_records_go_to_the_default_wallet() {
    assert_eq!(plano(&[tx("o")], &[], None).itens[0].desejado.as_ref().unwrap().carteira, Some(LIVRE));
}

// syncing again

fn origem(t: &Transacao) -> Retrato {
    let mut m = motor(None);
    m.plano(std::slice::from_ref(t), &[], de(), ate());
    m.origem_de(t)
}

#[test]
fn nothing_changed_unchanged() {
    let t = Tx {
        id: "p",
        category: Some("super"),
        ..Default::default()
    }
    .t();
    assert_eq!(plano(std::slice::from_ref(&t), &[importado(&t, None, None)], None).itens[0].tipo, Tipo::Igual);
}

#[test]
fn merge_screen_choices_survive_a_later_sync() {
    let t = tx("q");
    let r = importado(&t, Some(com_mudancas(&origem(&t), None, None, Some("Despesas Carro"), Some(CAIXINHA_CARRO))), None);
    assert_eq!(plano(&[t], &[r], None).itens[0].tipo, Tipo::Igual);
}

#[test]
fn a_dinzo_change_on_an_untouched_field_updates_only_that_field() {
    let t = Tx { id: "r", amount: 10.0, ..Default::default() }.t();
    let r = importado(&t, Some(com_mudancas(&origem(&t), None, None, Some("Despesas Carro"), Some(CAIXINHA_CARRO))), None);
    let p = plano(&[Tx { id: "r", amount: 12.0, ..Default::default() }.t()], &[r], None);
    let item = &p.itens[0];
    assert_eq!(item.tipo, Tipo::Atualizar);
    assert!(item.selecionado);
    let d = item.desejado.as_ref().unwrap();
    assert_eq!(d.valor, -12.0);
    assert_eq!(d.categoria.as_deref(), Some("Despesas Carro"));
    assert_eq!(d.carteira, Some(CAIXINHA_CARRO));
}

#[test]
fn a_dinzo_change_on_a_locally_edited_field_is_a_conflict_local_wins_by_default() {
    let t = Tx {
        id: "s",
        category: Some("super"),
        ..Default::default()
    }
    .t();
    let mut r = importado(&t, None, None);
    r.categoria = Some("Restaurante".into());
    let p = plano(
        &[Tx {
            id: "s",
            category: Some("luz"),
            ..Default::default()
        }
        .t()],
        &[r],
        None,
    );
    assert_eq!(p.itens[0].tipo, Tipo::Conflito);
    assert!(!p.itens[0].selecionado);
}

#[test]
fn a_local_edit_with_no_dinzo_change_stays_untouched() {
    let t = Tx {
        id: "t",
        category: Some("super"),
        ..Default::default()
    }
    .t();
    let mut r = importado(&t, None, None);
    r.titulo = Some("Mercado do bairro".into());
    assert_eq!(plano(&[t], &[r], None).itens[0].tipo, Tipo::Igual);
}

#[test]
fn a_wallet_changed_on_the_record_survives_dinzo_updates() {
    let t = Tx { id: "w1", amount: 10.0, ..Default::default() }.t();
    let mut r = importado(&t, None, None);
    r.carteira = Some(CAIXINHA_CARRO);
    let p = plano(&[Tx { id: "w1", amount: 15.0, ..Default::default() }.t()], &[r], None);
    let item = &p.itens[0];
    assert_eq!(item.tipo, Tipo::Atualizar);
    assert!(item.selecionado);
    assert_eq!(item.desejado.as_ref().unwrap().valor, -15.0);
    assert_eq!(item.desejado.as_ref().unwrap().carteira, Some(CAIXINHA_CARRO));
}

#[test]
fn categorising_in_dinzo_later_updates_the_record() {
    let c = || Config {
        inicio: NaiveDate::from_ymd_opt(2026, 10, 1).unwrap(),
        ..Config::default()
    };
    let r = importado(&tx("u"), None, Some(c()));
    let p = plano(
        &[Tx {
            id: "u",
            category: Some("luz"),
            ..Default::default()
        }
        .t()],
        &[r],
        Some(c()),
    );
    assert_eq!(p.itens[0].tipo, Tipo::Atualizar);
    assert_eq!(p.itens[0].desejado.as_ref().unwrap().categoria.as_deref(), Some("Luz"));
}

// removals

#[test]
fn a_linked_transaction_missing_from_the_window_is_never_deleted() {
    let r = importado(&Tx { id: "v", date: "2026-10-03", ..Default::default() }.t(), None, None);
    let p = plano(&[], &[r], None);
    assert_eq!(p.itens[0].tipo, Tipo::Apagar);
    assert!(!p.itens[0].selecionado);
    assert!(!p.itens[0].precisa_revisao());
}

#[test]
fn records_outside_the_fetched_window_are_left_alone() {
    let r = importado(&Tx { id: "w", date: "2026-08-15", ..Default::default() }.t(), None, None);
    assert!(plano(&[], &[r], None).itens.is_empty());
}

#[test]
fn a_linked_transaction_that_became_hidden_is_removed() {
    let r = importado(&tx("y"), None, None);
    let p = plano(&[Tx { id: "y", hidden: true, ..Default::default() }.t()], &[r], None);
    assert_eq!(p.itens[0].tipo, Tipo::Apagar);
    assert_eq!(p.itens[0].motivo, Some(Motivo::Escondida));
}

fn sumido(t: &Transacao) -> Registro {
    let mut r = importado(t, None, None);
    r.retrato = Vinculo::sumido(r.retrato.as_deref(), "2026-10-20");
    r
}

#[test]
fn a_record_already_marked_gone_is_left_as_it_is() {
    let r = sumido(
        &Tx {
            id: "sumida",
            date: "2026-10-09",
            amount: 50.0,
            ..Default::default()
        }
        .t(),
    );
    let p = plano(&[], &[r], None);
    assert!(p.do_tipo(Tipo::Apagar).next().is_none());
    assert_eq!(p.itens.len(), 1);
    assert_eq!(p.itens[0].tipo, Tipo::Igual);
}

#[test]
fn a_record_marked_gone_is_relinked_when_the_transaction_comes_back_reissued() {
    let r = sumido(
        &Tx {
            id: "sumida",
            date: "2026-10-09",
            amount: 50.0,
            ..Default::default()
        }
        .t(),
    );
    let p = plano(
        &[Tx {
            id: "sumida-2",
            date: "2026-10-08",
            amount: 50.0,
            ..Default::default()
        }
        .t()],
        &[r],
        None,
    );
    assert!(p.do_tipo(Tipo::Criar).next().is_none());
    assert_eq!(p.itens.len(), 1);
    assert_eq!(p.itens[0].existente.as_ref().unwrap().dinzo_id.as_deref(), Some("sumida"));
    assert_eq!(p.itens[0].transacao.as_ref().unwrap().id, "sumida-2");
}

#[test]
fn the_same_transaction_back_with_its_old_id_is_compared_as_usual() {
    let t = Tx {
        id: "sumida",
        date: "2026-10-09",
        amount: 50.0,
        ..Default::default()
    }
    .t();
    let r = sumido(&t);
    assert_eq!(plano(&[t], &[r], None).itens[0].tipo, Tipo::Igual);
}

#[test]
fn a_vanished_record_is_marked_gone_with_the_day() {
    let r = importado(&tx("z"), None, None);
    let item = Item {
        existente: Some(r.clone()),
        selecionado: false,
        ..Item::novo(Tipo::Apagar)
    };
    let retrato = retrato_sumido(&item, "2026-12-17").unwrap();
    assert!(retrato.contains("\"gone\":\"2026-12-17\""));
    assert_eq!(Vinculo::de_texto(Some(&retrato)).unwrap().sumiu.as_deref(), Some("2026-12-17"));
    // Já marcado: fica o dia em que sumiu.
    let mut marcado = r.clone();
    marcado.retrato = Some(retrato);
    let de_novo = retrato_sumido(&Item { existente: Some(marcado), ..item.clone() }, "2026-12-20").unwrap();
    assert!(de_novo.contains("2026-12-17"));
    // Tirado pela regra do app, com a transação ainda lá: não é sumiço.
    assert_eq!(
        retrato_sumido(
            &Item {
                transacao: Some(Tx { id: "z", hidden: true, ..Default::default() }.t()),
                motivo: Some(Motivo::Escondida),
                ..item
            },
            "2026-12-17"
        ),
        None
    );
}

#[test]
fn a_pending_purchase_re_issued_under_a_new_id_is_an_update_not_delete_create() {
    let r = importado(
        &Tx {
            id: "old",
            date: "2026-10-08",
            amount: 115.40,
            ..Default::default()
        }
        .t(),
        None,
        None,
    );
    let p = plano(
        &[Tx {
            id: "new",
            date: "2026-10-10",
            amount: 116.10,
            ..Default::default()
        }
        .t()],
        &[r],
        None,
    );
    assert_eq!(p.itens.len(), 1);
    let item = &p.itens[0];
    assert_eq!(item.tipo, Tipo::Atualizar);
    assert_eq!(item.existente.as_ref().unwrap().dinzo_id.as_deref(), Some("old"));
    assert_eq!(item.transacao.as_ref().unwrap().id, "new");
    assert_eq!(item.desejado.as_ref().unwrap().valor, -116.10);
}
