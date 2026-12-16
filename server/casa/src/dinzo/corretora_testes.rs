//! Os testes de `test/dinzo/broker_transfer_test.dart`.

use chrono::NaiveDate;

use super::config::{BancosDoDia, Config};
use super::modelos::{Categoria, Conta, Transacao};
use super::motor::*;
use super::motor_testes::categoria;

const CONTA: i64 = 1;
const INVESTIR: i64 = 3;

fn contas() -> Vec<Conta> {
    let c = |id: &str, titulo: &str, banco: &str| Conta {
        id: id.into(),
        tipo: "BANK".into(),
        titulo: titulo.into(),
        banco: Some(banco.into()),
        ..Default::default()
    };
    vec![
        c("nu", "Nu", "Nubank"),
        c("c6", "C6", "C6 Bank"),
        c("btg", "BTG Investimentos", "BTGPactual"),
        c("btgb", "BTG Banking", "BTGPactual"),
    ]
}

fn tx(id: &str, conta: &str, tipo: &str, valor: f64) -> Transacao {
    Transacao {
        id: id.into(),
        data: "2026-11-02".into(),
        tipo: tipo.into(),
        status: "POSTED".into(),
        valor,
        descricao: "Transferência enviada pelo Pix|Fulano de Tal".into(),
        conta: conta.into(),
        escondida: true,
        ..Default::default()
    }
}

fn com(mut t: Transacao, descricao: &str, escondida: bool) -> Transacao {
    t.descricao = descricao.into();
    t.escondida = escondida;
    t
}

fn em(mut t: Transacao, data: &str) -> Transacao {
    t.data = data.into();
    t
}

fn d(a: i32, m: u32, dia: u32) -> NaiveDate {
    NaiveDate::from_ymd_opt(a, m, dia).unwrap()
}

fn regras(produto: Option<fn(&str, &str) -> bool>) -> Regras {
    let mut r = Regras::com(BancosDoDia::default());
    r.conta_do_dia = Box::new(|c: &Conta| !c.id.starts_with("btg"));
    if let Some(p) = produto {
        r.produto_do_dia = Box::new(p);
    }
    r
}

fn motor(config: Config, categorias: Vec<Categoria>, produto: Option<fn(&str, &str) -> bool>, aportes_desde: Option<NaiveDate>) -> Motor {
    let mut m = Motor::novo(config, contas(), categorias, Some(CONTA));
    m.carteira_investir = Some(INVESTIR);
    m.regras = regras(produto);
    m.aportes_desde = aportes_desde;
    m
}

fn config(documentos: bool) -> Config {
    Config {
        inicio: d(2026, 10, 1),
        meus_documentos: if documentos { vec!["Fulano de Tal".into()] } else { vec![] },
        ..Config::default()
    }
}

fn plano(txs: &[Transacao]) -> Plano {
    motor(config(true), vec![], None, None).plano(txs, &[], d(2026, 10, 1), d(2026, 11, 30))
}

fn criados(p: &Plano) -> Vec<&Item> {
    p.do_tipo(Tipo::Criar).collect()
}

#[test]
fn a_pix_to_a_broker_is_money_changing_banks_still_to_invest() {
    let p = plano(&[
        tx("out", "nu", "DEBIT", 100.0),
        com(tx("in", "btg", "CREDIT", 100.0), "TRANSFERÊNCIA VIA PIX", true),
    ]);
    assert!(criados(&p).is_empty());
}

#[test]
fn money_back_from_a_broker_is_none_either() {
    let p = plano(&[
        com(tx("out", "btg", "DEBIT", 0.5), "Pix", true),
        com(tx("in", "c6", "CREDIT", 0.5), "Pix recebido Fulano de Tal", true),
    ]);
    assert!(criados(&p).is_empty());
}

#[test]
fn between_two_everyday_banks_it_stays_hidden() {
    let p = plano(&[
        tx("out", "nu", "DEBIT", 250.0),
        com(tx("in", "c6", "CREDIT", 250.0), "Pix recebido Fulano de Tal", true),
        com(tx("btg", "btg", "CREDIT", 250.0), "TRANSFERÊNCIA VIA PIX", true),
    ]);
    assert!(criados(&p).is_empty());
}

#[test]
fn a_purchase_of_the_same_amount_is_an_expense_nothing_else() {
    let p = plano(&[
        com(tx("loja", "nu", "DEBIT", 100.0), "LOJA", false),
        com(tx("in", "btg", "CREDIT", 100.0), "TRANSFERÊNCIA VIA PIX", true),
    ]);
    let c = criados(&p);
    assert_eq!(c.len(), 1);
    assert_eq!(c[0].transacao.as_ref().unwrap().id, "loja");
    assert_eq!(c[0].tipo_categoria, Some(DESPESA));
}

fn btg(id: &str, tipo: &str, valor: f64, descricao: &str) -> Transacao {
    em(com(tx(id, "btg", tipo, valor), descricao, true), "2026-11-06")
}

fn unico(p: &Plano) -> Item {
    let c = criados(p);
    assert_eq!(c.len(), 1, "{c:?}");
    c[0].clone()
}

#[test]
fn a_stock_bought_is_an_aporte_from_the_wallet_to_invest() {
    let item = unico(&plano(&[btg("liq", "DEBIT", 40.25, "LIQ BOLSA - VISTA BRUTO - PREGÃO: 04/11/2026 - EXEC.: 85 - S 46780")]));
    let d = item.desejado.as_ref().unwrap();
    assert_eq!(item.tipo_categoria, Some(INVESTIMENTO));
    assert_eq!(d.categoria.as_deref(), Some(APORTE));
    assert_eq!(d.carteira, Some(INVESTIR));
    assert_eq!(d.valor, -40.25);
    assert_eq!(d.titulo, "Compra de Ações no BTG");
    assert_eq!(d.tags, ["BTG"]);
}

#[test]
fn a_stock_sold_is_a_withdrawal_into_the_wallet_to_invest() {
    let item = unico(&plano(&[btg("liq", "CREDIT", 70.0, "LIQ BOLSA - VISTA BRUTO - PREGÃO: 05/11")]));
    let d = item.desejado.as_ref().unwrap();
    assert_eq!(d.categoria.as_deref(), Some(RESGATE));
    assert_eq!(d.carteira, Some(INVESTIR));
    assert_eq!(d.valor, 70.0);
    assert_eq!(d.titulo, "Venda de Ações no BTG");
}

#[test]
fn tesouro_bought_there_filed_under_no_investment_category() {
    let item = unico(&plano(&[btg("td", "DEBIT", 31.7, "Compra de Tesouro Direto: NTN-B 15/08/2032")]));
    assert_eq!(item.desejado.as_ref().unwrap().valor, -31.7);
    assert_eq!(item.desejado.as_ref().unwrap().titulo, "Compra de Tesouro no BTG");
}

#[test]
fn the_account_s_own_yield_box_is_money_staying_in_the_account() {
    let p = plano(&[
        btg("apl", "DEBIT", 80.4, "CONTA REMUNERADA - APLICAÇÃO AUTOMÁTICA"),
        btg("res", "CREDIT", 22.6, "CONTA REMUNERADA - RESGATE APLICAÇÃO"),
    ]);
    assert!(criados(&p).is_empty());
}

#[test]
fn a_product_chosen_as_everyday_money_there_is_no_order() {
    let p = motor(config(false), vec![], Some(|_, p| p == "Tesouro"), None).plano(
        &[btg("td", "DEBIT", 31.7, "Compra de Tesouro Direto: NTN-B 2032")],
        &[],
        d(2026, 10, 1),
        d(2026, 11, 30),
    );
    assert!(criados(&p).is_empty());
}

#[test]
fn btg_banking_btg_investimentos_stays_out_dinzo_hid_one_side() {
    let p = plano(&[
        em(com(tx("out", "btgb", "DEBIT", 0.1), "Tef", true), "2026-11-09"),
        em(com(tx("in", "btg", "CREDIT", 0.1), "RECEBIMENTO TRANSFERÊNCIA", false), "2026-11-09"),
    ]);
    assert!(criados(&p).is_empty());
    let motivos: std::collections::HashSet<_> = p.do_tipo(Tipo::Pulada).map(|i| i.motivo).collect();
    assert_eq!(motivos, [Some(Motivo::Escondida), Some(Motivo::ForaDosBancosDoDia)].into_iter().collect());
}

#[test]
fn the_broker_s_side_of_a_pix_to_it_stays_out_even_if_visible() {
    let p = plano(&[
        tx("out", "nu", "DEBIT", 100.0),
        com(tx("in", "btg", "CREDIT", 100.0), "TRANSFERÊNCIA A CRÉDITO VIA PIX", false),
    ]);
    assert!(criados(&p).is_empty());
}

#[test]
fn a_broker_s_own_entry_stays_out() {
    let p = plano(&[com(tx("jcp", "btg", "CREDIT", 3.21), "JUROS S/ CAPITAL BBAS3", false)]);
    let pulada: Vec<_> = p.do_tipo(Tipo::Pulada).collect();
    assert_eq!(pulada[0].motivo, Some(Motivo::ForaDosBancosDoDia));
}

#[test]
fn a_pix_to_someone_else_from_the_btg_is_an_expense() {
    let p = plano(&[
        com(tx("pix-out", "btgb", "DEBIT", 50.0), "Pix enviado Maria Souza", false),
        com(tx("rdb", "nu", "CREDIT", 50.0), "Resgate RDB", true),
    ]);
    let item = unico(&p);
    assert_eq!(item.transacao.as_ref().unwrap().id, "pix-out");
    assert_eq!(item.tipo_categoria, Some(DESPESA));
    assert_eq!(item.desejado.as_ref().unwrap().carteira, Some(CONTA));
    assert_eq!(item.desejado.as_ref().unwrap().valor, -50.0);
}

#[test]
fn the_btg_sends_only_pix_the_title_says_which_way() {
    let p = plano(&[
        com(tx("out", "btgb", "DEBIT", 0.13), "Pix", false),
        com(tx("in", "btgb", "CREDIT", 0.12), "Pix", false),
        com(tx("tef", "btgb", "DEBIT", 0.2), "Tef", false),
    ]);
    let titulos: std::collections::HashMap<String, String> = p
        .do_tipo(Tipo::Criar)
        .map(|i| (i.transacao.as_ref().unwrap().id.clone(), i.desejado.as_ref().unwrap().titulo.clone()))
        .collect();
    assert_eq!(titulos["out"], "Pix Enviado");
    assert_eq!(titulos["in"], "Pix Recebido");
    assert_eq!(titulos["tef"], "Transferência Enviada");
    assert_eq!(titulos.len(), 3);
}

#[test]
fn renamed_in_dinzo_an_entry_is_still_read_by_what_the_bank_wrote() {
    let renomeada = |id: &str, conta: &str, tipo: &str, banco: &str| Transacao {
        id: id.into(),
        data: "2026-11-10".into(),
        tipo: tipo.into(),
        valor: 50.0,
        descricao: "Nome que eu dei".into(),
        descricao_original: Some(banco.into()),
        conta: conta.into(),
        ..Default::default()
    };
    let p = plano(&[
        renomeada("fatura", "nu", "DEBIT", "Pagamento de fatura"),
        renomeada("div", "btg", "CREDIT", "DIVIDENDOS ITSA4"),
    ]);
    let motivos: std::collections::HashMap<String, Option<Motivo>> = p.itens.iter().map(|i| (i.transacao.as_ref().unwrap().id.clone(), i.motivo)).collect();
    assert_eq!(motivos["fatura"], Some(Motivo::EntreContas));
    assert_eq!(motivos["div"], Some(Motivo::ForaDosBancosDoDia));
}

// aportes whose other side Dinzo does not show

fn categorias() -> Vec<Categoria> {
    vec![
        categoria("invest", "Investimentos", None),
        categoria("aplicacao", "Aplicação", Some("invest")),
        categoria("proventos", "Proventos", Some("invest")),
        categoria("retirada", "Retirada", Some("invest")),
        categoria("servicos", "Assinaturas/Serviços", None),
    ]
}

fn sem_par(txs: &[Transacao], ligados: &[Registro], produto: Option<fn(&str, &str) -> bool>) -> Plano {
    motor(config(true), categorias(), Some(produto.unwrap_or(|_, _| true)), Some(d(2026, 11, 1))).plano(txs, ligados, d(2026, 10, 1), d(2026, 11, 30))
}

fn investido(id: &str, descricao: &str, data: &str) -> Transacao {
    Transacao {
        id: id.into(),
        data: data.into(),
        tipo: "DEBIT".into(),
        valor: 300.0,
        descricao: descricao.into(),
        conta: "nu".into(),
        categoria: Some("aplicacao".into()),
        ..Default::default()
    }
}

#[test]
fn a_pix_to_a_crypto_exchange_is_an_aporte_to_it() {
    let item = unico(&sem_par(&[investido("okx", "Transferência enviada pelo Pix|OKX SERVICOS DIGITAIS", "2026-11-08")], &[], None));
    let d = item.desejado.as_ref().unwrap();
    assert_eq!(item.tipo_categoria, Some(INVESTIMENTO));
    assert_eq!(d.categoria.as_deref(), Some(APORTE));
    assert_eq!(d.carteira, Some(INVESTIR));
    assert_eq!(d.valor, -300.0);
    assert_eq!(d.titulo, "Aporte do Nubank para o OKX");
}

#[test]
fn whatever_dinzo_files_the_pix_to_the_exchange_under() {
    let t = Transacao {
        valor: 500.0,
        descricao: "Transferência enviada pelo Pix|OKX SOCIEDADE PRESTADORA DE SERVICOS DE ATIVOS VIRTUAIS LTDA".into(),
        categoria: Some("servicos".into()),
        ..investido("okx", "", "2026-11-08")
    };
    let item = unico(&sem_par(&[t], &[], None));
    let d = item.desejado.as_ref().unwrap();
    assert_eq!(d.categoria.as_deref(), Some(APORTE));
    assert_eq!(d.carteira, Some(INVESTIR));
    assert_eq!(d.titulo, "Aporte do Nubank para o OKX");
}

#[test]
fn dinzo_gets_the_aporte_it_filed_elsewhere_under_investimentos() {
    let mal_arquivados = |txs: Vec<Transacao>| {
        let mut m = motor(config(false), categorias(), None, Some(d(2026, 11, 1)));
        m.plano(&txs, &[], d(2026, 10, 1), d(2026, 11, 30));
        m.aportes_mal_arquivados(&txs).into_iter().map(|(t, c)| (t.id.clone(), c.id)).collect::<Vec<_>>()
    };
    let pix = |id: &str, tipo: &str, categoria: &str| Transacao {
        id: id.into(),
        data: "2026-11-08".into(),
        tipo: tipo.into(),
        valor: 500.0,
        descricao: if tipo == "DEBIT" {
            "Transferência enviada pelo Pix|OKX SERVICOS DIGITAIS"
        } else {
            "Transferência recebida pelo Pix|OKX SERVICOS DIGITAIS"
        }
        .into(),
        conta: "nu".into(),
        categoria: Some(categoria.into()),
        ..Default::default()
    };
    assert_eq!(mal_arquivados(vec![pix("in", "DEBIT", "servicos")]), [("in".to_string(), "aplicacao".to_string())]);
    assert_eq!(mal_arquivados(vec![pix("back", "CREDIT", "servicos")]), [("back".to_string(), "retirada".to_string())]);
    assert!(mal_arquivados(vec![pix("in", "DEBIT", "aplicacao")]).is_empty());
    assert!(mal_arquivados(vec![com(tx("loja", "nu", "DEBIT", 80.0), "LOJA", false)]).is_empty());
}

#[test]
fn a_transfer_to_myself_whose_other_side_dinzo_does_not_show_is_money_changing_banks_too() {
    let p = sem_par(
        &[
            em(tx("ted", "c6", "DEBIT", 31.36), "2026-11-06"),
            em(com(tx("back", "nu", "CREDIT", 26.0), "Pix recebido de Fulano de Tal", true), "2026-11-07"),
        ],
        &[],
        None,
    );
    assert!(criados(&p).is_empty());
}

#[test]
fn a_transfer_that_failed_and_came_back_is_none() {
    let p = sem_par(
        &[
            em(com(tx("failed", "c6", "DEBIT", 31.36), "Transferência enviada Fulano de Tal", true), "2026-11-06"),
            em(com(tx("refund", "c6", "CREDIT", 31.36), "Reembolso de transferência enviada Fulano de Tal", false), "2026-11-06"),
            em(com(tx("sent", "c6", "DEBIT", 31.36), "Transferência enviada Fulano de Tal", true), "2026-11-06"),
        ],
        &[],
        None,
    );
    assert!(criados(&p).is_empty());
}

#[test]
fn money_that_stays_in_the_bank_and_its_yield_are_none() {
    let rend = Transacao {
        tipo: "CREDIT".into(),
        valor: 0.53,
        descricao: "Rendimentos".into(),
        categoria: Some("proventos".into()),
        ..investido("rend", "", "2026-11-08")
    };
    let p = sem_par(
        &[
            investido("rdb", "Aplicação RDB", "2026-11-08"),
            investido("acoes", "Compra de Renda Variável", "2026-11-08"),
            rend,
        ],
        &[],
        None,
    );
    assert!(criados(&p).is_empty());
}

fn no_c6(id: &str, tipo: &str, descricao: &str, valor: f64) -> Transacao {
    Transacao {
        tipo: tipo.into(),
        valor,
        conta: "c6".into(),
        ..investido(id, descricao, "2026-11-17")
    }
}

#[test]
fn the_c6_moving_its_own_cdbs_is_money_that_stays_in_the_bank() {
    let p = sem_par(
        &[
            no_c6("aplica", "DEBIT", "APLICAÇÃO DE CDB", 20.53),
            no_c6("garant", "DEBIT", "CDB C6 LIM.GARANT.", 20.53),
            no_c6("volta", "CREDIT", "CDB C6 LIM. GARANT.", 20.53),
            no_c6("resgate", "CREDIT", "RESGATE DE CDB", 20.53),
        ],
        &[],
        None,
    );
    assert!(criados(&p).is_empty());
    let escolhido = sem_par(
        &[
            no_c6("aplica", "DEBIT", "APLICAÇÃO DE CDB", 20.53),
            no_c6("resgate", "CREDIT", "RESGATE DE CDB", 20.53),
        ],
        &[],
        Some(|b, p| !(b == "C6" && p == "CDB")),
    );
    let mut titulos: Vec<String> = criados(&escolhido).iter().map(|i| i.desejado.as_ref().unwrap().titulo.clone()).collect();
    titulos.sort();
    assert_eq!(titulos, ["Compra de CDB no C6", "Resgate de CDB no C6"]);
    assert!(criados(&escolhido).iter().all(|i| i.desejado.as_ref().unwrap().carteira == Some(INVESTIR)));
}

#[test]
fn any_bank_moving_its_own_products_stays_whatever_its_wording() {
    let p = sem_par(
        &[
            no_c6("inter", "DEBIT", "APLICACAO CDB DI LIQUIDEZ", 120.0),
            no_c6("lci", "CREDIT", "RESG LCI 90D", 120.0),
            no_c6("picpay", "DEBIT", "Guardado no Cofrinho", 120.0),
            no_c6("itau", "DEBIT", "APLIC AUT MAIS", 120.0),
            no_c6("santander", "CREDIT", "RESGATE CONTAMAX", 120.0),
        ],
        &[],
        None,
    );
    assert!(criados(&p).is_empty());
}

#[test]
fn a_pix_to_a_stock_broker_is_money_changing_banks_even_when_dinzo_files_it_under_investimentos() {
    let p = sem_par(&[no_c6("pix", "DEBIT", "Pix enviado para XP Investimentos CDB", 300.0)], &[], None);
    assert!(criados(&p).is_empty());
}

#[test]
fn tesouro_bought_in_an_everyday_bank_follows_the_choice_of_the_product_there() {
    let txs = [Transacao {
        valor: 9918.49,
        ..investido("tesouro", "Aplicação em Tesouro Direto", "2026-11-18")
    }];
    assert!(criados(&sem_par(&txs, &[], None)).is_empty());
    let escolhido = sem_par(&txs, &[], Some(|_, p| p != "Tesouro"));
    assert_eq!(unico(&escolhido).desejado.as_ref().unwrap().valor, -9918.49);
}

#[test]
fn stocks_chosen_as_an_investment_in_the_nubank_the_order_leaves_the_wallets_an_entry_that_does_not_say_the_product_stays() {
    let nu = |id: &str, tipo: &str, valor: f64, texto: &str| Transacao {
        tipo: tipo.into(),
        valor,
        ..investido(id, texto, "2026-11-10")
    };
    let txs = [
        nu("ordem", "DEBIT", 2500.4, "Compra de Renda Variável"),
        nu("sobra", "CREDIT", 20.24, "Valor recebido de Investimentos"),
    ];
    assert!(criados(&sem_par(&txs, &[], None)).is_empty());
    let escolhido = sem_par(&txs, &[], Some(|_, p| p != "Ações"));
    assert_eq!(criados(&escolhido).iter().map(|i| i.desejado.as_ref().unwrap().valor).collect::<Vec<_>>(), [-2500.4]);
}

fn ordem(descricao: &str) -> Transacao {
    Transacao {
        id: "bbas3".into(),
        data: "2026-11-24".into(),
        tipo: "DEBIT".into(),
        valor: 1200.5,
        descricao: descricao.into(),
        descricao_original: Some("Compra de Renda Variável".into()),
        conta: "nu".into(),
        ..Default::default()
    }
}

#[test]
fn a_nubank_stock_order_renamed_by_the_user_is_still_an_aporte() {
    let item = unico(&sem_par(&[ordem("BBAS3 X 100")], &[], Some(|_, p| p != "Ações")));
    let d = item.desejado.as_ref().unwrap();
    assert_eq!(item.tipo_categoria, Some(INVESTIMENTO));
    assert_eq!(d.categoria.as_deref(), Some(APORTE));
    assert_eq!(d.carteira, Some(INVESTIR));
    assert_eq!(d.valor, -1200.5);
}

#[test]
fn an_aporte_renamed_keeps_the_name_after_a_sync_from_scratch() {
    let titulo = |t: Transacao| unico(&sem_par(&[t], &[], Some(|_, p| p != "Ações"))).desejado.unwrap().titulo;
    assert_eq!(titulo(ordem("BBAS3 X 100")), "BBAS3 X 100");
    assert_eq!(titulo(ordem("Compra de Renda Variável")), "Compra de Ações no Nubank");
}

#[test]
fn before_the_wallets_explain_each_month_it_is_in_their_balances() {
    let okx = investido("okx", "Transferência enviada pelo Pix|OKX SERVICOS DIGITAIS", "2026-10-08");
    assert!(criados(&sem_par(std::slice::from_ref(&okx), &[], None)).is_empty());
    let registrado = Registro {
        id: 9,
        titulo: Some("Aporte do Nubank para o OKX".into()),
        valor: Some(-300.0),
        data: "20261008".into(),
        categoria: Some(APORTE.into()),
        tipo_categoria: Some(INVESTIMENTO),
        carteira: Some(INVESTIR),
        dinzo_id: Some("okx".into()),
        ..Default::default()
    };
    let p = sem_par(&[okx], &[registrado], None);
    assert!(p.do_tipo(Tipo::Apagar).next().is_none());
}

// money_on_the_way_test.dart: what the sync sees leaving

fn a_caminho(tesouro_e_dinheiro: bool, txs: &[Transacao]) -> Vec<(String, String, f64)> {
    let nu = Conta {
        id: "nu".into(),
        tipo: "BANK".into(),
        titulo: "Nu".into(),
        banco: Some("Nubank".into()),
        ..Default::default()
    };
    let mut m = Motor::novo(Config { inicio: d(2026, 10, 1), ..Config::default() }, vec![nu], vec![], Some(1));
    m.carteira_investir = Some(3);
    m.regras.conta_do_dia = Box::new(|_| true);
    m.regras.produto_do_dia = if tesouro_e_dinheiro { Box::new(|_, _| true) } else { Box::new(|_, p| p != "Tesouro") };
    m.a_caminho(txs).into_iter().map(|a| (a.banco, a.produto, a.valor)).collect()
}

fn saindo(id: &str, tipo: &str, valor: f64, texto: &str) -> Transacao {
    Transacao {
        id: id.into(),
        data: "2026-11-18".into(),
        tipo: tipo.into(),
        valor,
        descricao: texto.into(),
        conta: "nu".into(),
        categoria: Some("aplicacao".into()),
        ..Default::default()
    }
}

#[test]
fn tesouro_and_cdb_kept_as_everyday_money_in_the_bank() {
    let enviados = a_caminho(
        true,
        &[
            saindo("t", "DEBIT", 9918.49, "Aplicação em Tesouro Direto"),
            saindo("rdb", "DEBIT", 100.0, "Aplicação RDB"),
            saindo("volta", "CREDIT", 50.0, "Resgate RDB"),
        ],
    );
    assert_eq!(
        enviados,
        [
            ("Nubank".to_string(), "Tesouro".to_string(), 9918.49),
            ("Nubank".to_string(), "CDB".to_string(), 100.0)
        ]
    );
}

#[test]
fn tesouro_chosen_as_an_investment_there_is_an_aporte_not_money() {
    assert!(a_caminho(false, &[saindo("t", "DEBIT", 9918.49, "Aplicação em Tesouro Direto")]).is_empty());
}
