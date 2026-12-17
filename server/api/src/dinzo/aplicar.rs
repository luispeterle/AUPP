//! Uma sincronização com a Dinzo (`dinzo-sync-service.dart`: `prepare` e `apply`), no banco de um espaço. A busca
//! na Dinzo fica fora do banco; o que ela decide é gravado numa transação só: falhou no meio, nada fica.

use std::collections::{HashMap, HashSet};

use chrono::{Datelike, Local, NaiveDate, TimeZone};
use rusqlite::{Connection, Transaction};
use serde_json::{Map, Value, json};

use super::api::{Dinzo, ErroDinzo};
use super::catalogo;
use super::categorias_dinzo::{Mae, categoria_da_dinzo};
use super::config::{BancosDoDia, Config};
use super::dinheiro::{self, DinheiroDoDia, FUSO, Saldos};
use super::modelos::{Categoria, Conexao, Conta, Investimento, Transacao};
use super::motor::{self, Item, Motor, Plano, Registro, Retrato, Tipo, Vinculo};
use super::ordens;
use super::pessoas::{DoEspaco, PRINCIPAL, Pessoas};
use crate::bancos::Erro;
use crate::metodos::categorias::garantir;
use crate::metodos::util::{inserir, linhas};

/// Os dias que a sincronização rápida lê (`quickWindowDays`).
pub const JANELA_RAPIDA: i64 = 30;

/// O que a sincronização sabe antes de buscar na Dinzo: lido dos bancos (o do servidor e o do espaço).
pub struct Contexto {
    pub espaco: String,
    pub config: Config,
    pub pessoas_json: Option<String>,
    pub bancos: BancosDoDia,
    /// As carteiras que somam no total (`TotalWallets`, do espaço).
    pub totais: Vec<String>,
    /// A última sincronização deste espaço.
    pub ultima: Option<NaiveDate>,
    pub enviados: Vec<motor::ACaminho>,
}

/// `DinzoPreparedSync`.
pub struct Preparado {
    pub plano: Plano,
    pub transacoes: Vec<Transacao>,
    pub de: NaiveDate,
    pub ate: NaiveDate,
    pub motor: Motor,
    pub categorias: Vec<Categoria>,
    pub atencao: Vec<String>,
    pub completa: bool,
    pub contas: Vec<Conta>,
    pub conexoes: Vec<Conexao>,
    pub posicoes: Vec<Investimento>,
    pub outros_cartoes: Vec<Transacao>,
    pub a_caminho: Vec<motor::ACaminho>,
    pub pessoas: Pessoas,
}

/// `DinzoApplyResult`.
#[derive(Debug, Default, Clone, PartialEq)]
pub struct Resultado {
    pub criados: usize,
    pub atualizados: usize,
    pub removidos: usize,
    pub itens: Vec<String>,
    pub avisos: Vec<String>,
}

impl Resultado {
    pub fn resumo(&self) -> String {
        format!("{} novos, {} atualizados, {} removidos", self.criados, self.atualizados, self.removidos)
    }
}

/// A data local do lançamento ("AAAAMMDD", `Record.date`).
pub fn data_local(utc_ms: i64, fuso: Option<&str>) -> String {
    let fuso: chrono_tz::Tz = fuso.and_then(|f| f.parse().ok()).unwrap_or(chrono_tz::America::Sao_Paulo);
    let quando = chrono::DateTime::from_timestamp_millis(utc_ms).unwrap_or_default().with_timezone(&fuso);
    quando.format("%Y%m%d").to_string()
}

/// `_utcNoon`: o dia da Dinzo ao meio-dia no fuso do servidor, para fuso nenhum mudar o dia.
pub fn meio_dia(dia: &str) -> i64 {
    let d = NaiveDate::parse_from_str(dia.get(..10).unwrap_or(dia), "%Y-%m-%d").unwrap_or_default();
    let fuso: chrono_tz::Tz = FUSO.parse().unwrap();
    fuso.from_local_datetime(&d.and_hms_opt(12, 0, 0).unwrap()).single().map(|t| t.timestamp_millis()).unwrap_or_default()
}

/// `linkedRecords`: os lançamentos que vieram da Dinzo, com categoria e tags.
pub fn ligados(con: &Connection) -> Result<Vec<Registro>, Erro> {
    let rows = linhas(
        con,
        "SELECT m.*, c.category_type AS tipo_cat, GROUP_CONCAT(rt.tag_name) AS tags FROM records AS m LEFT JOIN categories AS c \
         ON m.category_name = c.name AND m.category_type = c.category_type LEFT JOIN records_tags AS rt ON m.id = rt.record_id \
         WHERE m.dinzo_id IS NOT NULL AND m.dinzo_id NOT LIKE 'livre:%' GROUP BY m.id",
        [],
    )?;
    Ok(rows.as_array().unwrap().iter().map(registro_da_linha).collect())
}

fn registro_da_linha(r: &Value) -> Registro {
    Registro {
        id: r["id"].as_i64().unwrap_or(0),
        titulo: r["title"].as_str().map(str::to_string),
        valor: r["value"].as_f64(),
        data: data_local(r["datetime"].as_i64().unwrap_or(0), r["timezone"].as_str()),
        categoria: r["category_name"].as_str().map(str::to_string),
        tipo_categoria: r["category_type"].as_i64(),
        carteira: r["wallet_id"].as_i64(),
        tags: r["tags"].as_str().map(|t| t.split(',').map(str::to_string).collect()).unwrap_or_default(),
        dinzo_id: r["dinzo_id"].as_str().map(str::to_string),
        retrato: r["dinzo_snapshot"].as_str().map(str::to_string),
        descricao: r["description"].as_str().map(str::to_string),
        reembolso: r["refund_link"].as_str().map(str::to_string),
    }
}

/// O que o espaço já tem que a preparação precisa: começou, carteiras de cada pessoa, desde quando há ajustes.
pub struct DoBanco {
    comecou: bool,
    ligados: Vec<Registro>,
    carteira_padrao: Option<i64>,
    carteira_investir: Option<i64>,
    aportes_desde: Option<NaiveDate>,
    padrao_de: HashMap<String, i64>,
    investir_de: HashMap<String, Option<i64>>,
    desde_de: HashMap<String, Option<NaiveDate>>,
}

fn ler_do_banco(con: &Connection, outras: &[String], pessoas: &Pessoas) -> Result<DoBanco, Erro> {
    let mut d = DoBanco {
        comecou: dinheiro::comecou(con)?,
        ligados: ligados(con)?,
        carteira_padrao: dinheiro::carteira_padrao(con, None)?,
        carteira_investir: dinheiro::carteira_investir(con, None)?,
        aportes_desde: dinheiro::ajustado_desde(con, None)?,
        padrao_de: HashMap::new(),
        investir_de: HashMap::new(),
        desde_de: HashMap::new(),
    };
    for p in outras {
        if let Some(w) = dinheiro::garantir_carteiras(con, Some(p), &pessoas.nome_de(p))? {
            d.padrao_de.insert(p.clone(), w);
        }
        d.investir_de.insert(p.clone(), dinheiro::carteira_investir(con, Some(p))?);
        d.desde_de.insert(p.clone(), dinheiro::ajustado_desde(con, Some(p))?);
    }
    Ok(d)
}

/// `prepare`: busca na Dinzo e calcula o plano. [completa] lê tudo desde o início da configuração; a rápida, os
/// últimos 30 dias, o mês passado inteiro e tudo desde a última (menos uma folga).
pub async fn preparar(
    dinzo: &Dinzo, ctx: &Contexto, completa: bool, atualizar_bancos: bool,
    banco_do_espaco: impl Fn(&dyn Fn(&Connection) -> Result<DoBanco, Erro>) -> Result<DoBanco, Erro>,
) -> Result<Preparado, ErroOuBanco> {
    let conexoes = dinzo.conexoes().await?;
    let pessoas = Pessoas::de(ctx.pessoas_json.as_deref(), &conexoes);
    let espaco = DoEspaco { pessoas: &pessoas, principal: ctx.espaco.clone() };
    let mut atencao = Vec::new();
    if atualizar_bancos {
        atencao = dinzo.atualizar_conexoes(|c| c.contas.iter().any(|a| espaco.inclui(Some(a)))).await?;
        dinzo.esperar_conexoes(std::time::Duration::from_secs(if completa { 90 } else { 25 })).await?;
    }
    let contas = dinzo.contas().await?;
    let categorias = dinzo.categorias().await?;
    let mut posicoes = dinzo.investimentos_agora().await?;
    com_corretoras(dinzo, &mut posicoes).await;
    let outras: Vec<String> = espaco.pessoas_das_contas(&contas).into_iter().filter(|p| *p != ctx.espaco).collect();
    let do_banco = banco_do_espaco(&|con| ler_do_banco(con, &outras, &pessoas))?;
    // A primeira sincronização traz a história inteira.
    let completa = completa || !do_banco.comecou;
    let hoje = Local::now().date_naive();
    let rapida = hoje - chrono::Duration::days(JANELA_RAPIDA);
    // O mês passado desde o começo: o rendimento dele ainda pode ser completado com o que chegou atrasado.
    let mut inicio = NaiveDate::from_ymd_opt(hoje.year(), hoje.month(), 1).unwrap() - chrono::Duration::days(1);
    inicio = NaiveDate::from_ymd_opt(inicio.year(), inicio.month(), 1).unwrap() - chrono::Duration::days(1);
    if rapida < inicio {
        inicio = rapida;
    }
    if let Some(u) = ctx.ultima {
        let desde = u - chrono::Duration::days(10);
        if desde < inicio {
            inicio = desde;
        }
    }
    let de = if completa || inicio < ctx.config.inicio { ctx.config.inicio } else { inicio };
    let ate = hoje + chrono::Duration::days(45);
    let buscadas = dinzo.transacoes(de, ate).await?;
    let outros_cartoes = espaco.em_cartao_de_outra(&buscadas);
    let transacoes = espaco.transacoes_visiveis(buscadas);
    let pessoas_regras = pessoas.clone();
    let principal = ctx.espaco.clone();
    let mut m = Motor::novo(ctx.config.clone(), contas.clone(), categorias.clone(), do_banco.carteira_padrao);
    m.carteira_investir = do_banco.carteira_investir;
    m.aportes_desde = do_banco.aportes_desde;
    m.carteira_padrao_de = do_banco.padrao_de;
    m.carteira_investir_de = do_banco.investir_de;
    m.aportes_desde_de = do_banco.desde_de;
    m.regras = regras(&ctx.bancos, pessoas_regras, principal);
    let ligados_visiveis: Vec<Registro> = do_banco
        .ligados
        .into_iter()
        .filter(|r| espaco.inclui(Vinculo::de_texto(r.retrato.as_deref()).and_then(|v| v.origem.conta).as_deref()))
        .collect();
    let plano = m.plano(&transacoes, &ligados_visiveis, de, ate);
    let a_caminho = m.a_caminho(&transacoes);
    Ok(Preparado {
        plano,
        transacoes,
        de,
        ate,
        motor: m,
        categorias,
        atencao,
        completa,
        contas,
        conexoes,
        posicoes,
        outros_cartoes,
        a_caminho,
        pessoas,
    })
}

/// Erro de uma preparação: da Dinzo ou do banco.
#[derive(Debug)]
pub enum ErroOuBanco {
    Dinzo(ErroDinzo),
    Banco(Erro),
}

impl From<ErroDinzo> for ErroOuBanco {
    fn from(e: ErroDinzo) -> Self {
        ErroOuBanco::Dinzo(e)
    }
}

impl From<Erro> for ErroOuBanco {
    fn from(e: Erro) -> Self {
        ErroOuBanco::Banco(e)
    }
}

impl std::fmt::Display for ErroOuBanco {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            ErroOuBanco::Dinzo(e) => write!(f, "{e}"),
            ErroOuBanco::Banco(e) => write!(f, "{e}"),
        }
    }
}

/// `InvestmentsCache.withBrokers`: onde cada posição está (pelo MCP); sem resposta, ficam como vieram.
pub async fn com_corretoras(dinzo: &Dinzo, posicoes: &mut [Investimento]) {
    let onde = match dinzo.corretoras().await {
        Ok(o) => o,
        Err(e) => {
            tracing::warn!("Não deu para saber onde estão os investimentos: {e}");
            return;
        }
    };
    for p in posicoes.iter_mut() {
        let id = match &p.bruto["id"] {
            Value::String(s) => s.clone(),
            outro => outro.to_string(),
        };
        if let Some((conexao, corretora)) = onde.get(&id).or_else(|| onde.get(&p.chave)) {
            p.corretora = Some(corretora.clone());
            p.bruto["broker"] = corretora.clone().into();
            if let Some(c) = conexao {
                p.bruto["broker_connection"] = c.clone().into();
            }
        }
    }
}

/// As regras do motor para o espaço [principal]: os bancos do dia escolhidos e de quem é cada conta.
pub fn regras(bancos: &BancosDoDia, pessoas: Pessoas, principal: String) -> motor::Regras {
    let (b0, b1, b2) = (bancos.clone(), bancos.clone(), bancos.clone());
    let (p0, p1, p2, p3) = (pessoas.clone(), pessoas.clone(), pessoas.clone(), pessoas);
    let (pr0, pr1, pr2) = (principal.clone(), principal.clone(), principal);
    motor::Regras {
        conta_do_dia: Box::new(move |c| {
            let dona = p0.dona_da_conta(Some(&c.id));
            b0.guarda_conta(c, (dona != pr0).then_some(dona.as_str()))
        }),
        banco_do_dia: Box::new(move |chave| b1.do_dia(chave)),
        produto_do_dia: Box::new(move |chave, p| b2.guarda_produto(chave, p)),
        pessoa_da_conta: Box::new(move |conta| {
            let dona = p1.dona_da_conta(conta);
            (dona != pr1).then_some(dona)
        }),
        comprador: Box::new(move |conta, cartao| DoEspaco { pessoas: &p2, principal: pr2.clone() }.compradora(conta, cartao)),
        documentos_de: Box::new(move |p| p3.documentos_de(p)),
    }
}

fn linha_de_lancamento(d: &Retrato, origem: &Retrato, tx: &Transacao, categoria: Option<(&str, i64)>, descricao: Option<&str>) -> Map<String, Value> {
    json!({"id": null, "title": d.titulo, "value": d.valor, "datetime": meio_dia(&d.data), "timezone": FUSO,
        "category_name": categoria.map(|c| c.0), "category_type": categoria.map(|c| c.1), "description": descricao, "recurrence_id": null,
        "wallet_id": d.carteira, "transfer_wallet_id": null, "dinzo_id": tx.id,
        "dinzo_snapshot": Vinculo { origem: origem.clone(), aplicado: d.clone(), sumiu: None }.texto(),
        "estimate_link": null, "refund_link": null, "budget_group": null})
    .as_object()
    .unwrap()
    .clone()
}

/// `_changes`: "valor −40.00→−45.90; categoria A→B" para o histórico da sincronização.
fn mudancas(antes: &Retrato, depois: &Retrato) -> String {
    let mut p = Vec::new();
    if antes.valor != depois.valor {
        p.push(format!("valor {:.2}→{:.2}", antes.valor, depois.valor));
    }
    if antes.titulo != depois.titulo {
        p.push(format!("nome \"{}\"→\"{}\"", antes.titulo, depois.titulo));
    }
    if antes.categoria != depois.categoria {
        p.push(format!("categoria {}→{}", antes.categoria.as_deref().unwrap_or("null"), depois.categoria.as_deref().unwrap_or("null")));
    }
    if antes.data != depois.data {
        p.push(format!("data {}→{}", antes.data, depois.data));
    }
    if antes.carteira != depois.carteira {
        p.push(format!(
            "carteira {}→{}",
            antes.carteira.map(|c| c.to_string()).unwrap_or("null".into()),
            depois.carteira.map(|c| c.to_string()).unwrap_or("null".into())
        ));
    }
    let (a, b): (HashSet<&String>, HashSet<&String>) = (antes.tags.iter().collect(), depois.tags.iter().collect());
    if a != b {
        p.push(format!("tags {}→{}", antes.tags.join(","), depois.tags.join(",")));
    }
    if p.is_empty() { "sem mudança visível".into() } else { p.join("; ") }
}

/// As categorias do espaço e as que a sincronização cria pelo caminho (`categoryFor`).
struct Categorias<'a> {
    por_chave: HashMap<String, Map<String, Value>>,
    pais: HashMap<String, String>,
    cores: HashMap<String, String>,
    tx: &'a Transaction<'a>,
}

impl Categorias<'_> {
    fn de(&mut self, nome: Option<&str>, tipo: i64) -> Result<Option<(String, i64)>, Erro> {
        let Some(nome) = nome else { return Ok(None) };
        let chave = format!("{nome}|{tipo}");
        let mae_nome = self.pais.get(nome).cloned();
        let mae = match &mae_nome {
            Some(n) => self.de(Some(n), tipo)?.and_then(|_| self.por_chave.get(&format!("{n}|{tipo}")).cloned()),
            None => None,
        };
        match self.por_chave.get(&chave).cloned() {
            None => {
                let m = mae.as_ref().map(|m| Mae {
                    nome: m["name"].as_str().unwrap_or(""),
                    cor: m["color"].as_str(),
                    icone: m["icon"].as_i64(),
                });
                let nova = categoria_da_dinzo(nome, tipo, m.as_ref(), self.cores.get(nome).map(String::as_str));
                inserir(self.tx, "categories", &nova, "OR IGNORE")?;
                self.por_chave.insert(chave, nova);
            }
            Some(mut existente) => {
                if let Some(m) = &mae {
                    let mae_n = m["name"].as_str().unwrap_or("");
                    if existente["parent_name"].as_str() != Some(mae_n) {
                        self.tx.execute("UPDATE categories SET parent_name = ?1 WHERE name = ?2 AND category_type = ?3", (mae_n, nome, tipo))?;
                        existente.insert("parent_name".into(), mae_n.into());
                        self.por_chave.insert(chave, existente);
                    }
                }
            }
        }
        Ok(Some((nome.to_string(), tipo)))
    }
}

fn trocar_tags(tx: &Transaction, id: i64, tirar: &[String], por: &[String]) -> Result<(), Erro> {
    for t in tirar {
        tx.execute("DELETE FROM records_tags WHERE record_id = ?1 AND tag_name = ?2", (id, t))?;
    }
    for t in por {
        tx.execute("INSERT OR IGNORE INTO records_tags (record_id, tag_name) VALUES (?1, ?2)", (id, t))?;
    }
    Ok(())
}

fn dia(d: NaiveDate) -> String {
    d.format("%Y-%m-%d").to_string()
}

fn linha_do_registro(r: &Registro) -> String {
    format!(
        "{} {:.2} {} (dinzo {}, registro {})",
        Retrato::do_registro(r, None, &[]).data,
        r.valor.unwrap_or(0.0),
        r.titulo.as_deref().unwrap_or(""),
        r.dinzo_id.as_deref().unwrap_or(""),
        r.id
    )
}

/// O que a aplicação precisa além do plano.
pub struct ParaAplicar<'a> {
    pub preparado: &'a Preparado,
    pub ctx: &'a Contexto,
    /// As posições com as movimentações (da carteira do dia), para as ordens da corretora.
    pub investimentos: &'a [Investimento],
    pub hoje: NaiveDate,
}

/// `apply`: os itens marcados do plano, depois as ordens, as notas do banco e o dinheiro do dia. Tudo em [tx].
pub fn aplicar(tx: &Transaction, a: &ParaAplicar) -> Result<Resultado, Erro> {
    let p = a.preparado;
    let mut r = Resultado::default();
    let espaco = DoEspaco {
        pessoas: &p.pessoas,
        principal: a.ctx.espaco.clone(),
    };
    let primeira = !dinheiro::comecou(tx)?;
    let comecaram: HashMap<String, bool> = espaco
        .pessoas_das_contas(&p.contas)
        .into_iter()
        .filter(|x| *x != a.ctx.espaco)
        .map(|x| Ok((x.clone(), dinheiro::comecou_para(tx, &x)?)))
        .collect::<Result<_, Erro>>()?;
    // Aportes e resgates usam as categorias do app, não as da Dinzo.
    for item in &p.plano.itens {
        if item.tipo_categoria == Some(motor::INVESTIMENTO) {
            let resgate = item.desejado.as_ref().and_then(|d| d.categoria.as_deref()) == Some(motor::RESGATE);
            garantir(tx, &if resgate { dinheiro::categoria_resgate() } else { dinheiro::categoria_aporte() })?;
        }
    }
    let todas = linhas(tx, "SELECT * FROM categories", [])?;
    let mut cats = Categorias {
        por_chave: todas
            .as_array()
            .unwrap()
            .iter()
            .filter_map(|c| Some((format!("{}|{}", c["name"].as_str()?, c["category_type"].as_i64()?), c.as_object()?.clone())))
            .collect(),
        pais: p.motor.titulos_dos_pais(),
        cores: p.categorias.iter().filter(|c| c.pai.is_none()).filter_map(|c| Some((c.titulo.clone(), c.cor.clone()?))).collect(),
        tx,
    };
    // Cada banco conectado tem a sua tag, usada ou não.
    for c in p.motor.contas.values() {
        if !c.arquivada && c.banco.is_some() {
            tx.execute("INSERT OR IGNORE INTO fork_tags (name) VALUES (?1)", [motor::nome_do_banco(c)])?;
        }
    }
    let mut apagar = Vec::new();
    for item in &p.plano.itens {
        match item.tipo {
            Tipo::Criar if item.selecionado => {
                let (d, t) = (item.desejado.as_ref().unwrap(), item.transacao.as_ref().unwrap());
                r.itens
                    .push(format!("+ {} {:.2} {} [{}] (dinzo {})", d.data, d.valor, d.titulo, d.categoria.as_deref().unwrap_or("sem categoria"), t.id));
                let cat = cats.de(d.categoria.as_deref(), item.tipo_categoria.unwrap_or(motor::DESPESA))?;
                let linha = linha_de_lancamento(d, item.origem.as_ref().unwrap(), t, cat.as_ref().map(|(n, k)| (n.as_str(), *k)), item.descricao.as_deref());
                // Uma transação da Dinzo que já está aqui continua um lançamento só.
                if tx.query_row("SELECT 1 FROM records WHERE dinzo_id = ?1", [&t.id], |_| Ok(())).is_ok() {
                    continue;
                }
                inserir(tx, "records", &linha, "")?;
                let id = tx.last_insert_rowid();
                trocar_tags(tx, id, &[], &d.tags)?;
                r.criados += 1;
            }
            Tipo::Atualizar | Tipo::Conflito => atualizar(tx, item, &mut cats, &mut r)?,
            Tipo::Apagar => {
                let Some(existente) = &item.existente else { continue };
                if let Some(marcado) = motor::retrato_sumido(item, &dia(a.hoje)).filter(|g| Some(g) != existente.retrato.as_ref()) {
                    // A transação sumiu da Dinzo: o lançamento fica, marcado para investigar, em todo aparelho.
                    tx.execute("UPDATE records SET dinzo_snapshot = ?1 WHERE id = ?2", (&marcado, existente.id))?;
                    tx.execute("INSERT OR IGNORE INTO fork_tags (name) VALUES (?1)", [catalogo::SUMIU])?;
                    trocar_tags(tx, existente.id, &[], &[catalogo::SUMIU.to_string()])?;
                    r.itens.push(format!("! sumiu da Dinzo: {}", linha_do_registro(existente)));
                    r.avisos.push(format!("Sumiu da Dinzo e ficou aqui, marcado para investigar: {}", linha_do_registro(existente)));
                }
                if item.selecionado {
                    r.itens.push(format!("− {}", linha_do_registro(existente)));
                    apagar.push(existente.id);
                }
            }
            _ => {}
        }
    }
    // O que tinha sumido e voltou (com o mesmo id ou reemitido) perde a marca.
    for item in &p.plano.itens {
        let (Some(_), Some(existente)) = (&item.transacao, &item.existente) else { continue };
        let Some(v) = Vinculo::de_texto(existente.retrato.as_deref()).filter(|v| v.sumiu.is_some()) else { continue };
        if item.tipo == Tipo::Apagar {
            continue;
        }
        trocar_tags(tx, existente.id, &[catalogo::SUMIU.to_string()], &[])?;
        if item.tipo == Tipo::Igual {
            tx.execute("UPDATE records SET dinzo_snapshot = ?1 WHERE id = ?2", (Vinculo { sumiu: None, ..v }.texto(), existente.id))?;
        }
        r.itens.push(format!("= voltou à Dinzo: {}", linha_do_registro(existente)));
    }
    for id in &apagar {
        // A parte paga com caixinha vai junto.
        tx.execute("DELETE FROM records WHERE dinzo_id IN (SELECT 'livre:split:' || dinzo_id FROM records WHERE id = ?1 AND dinzo_id IS NOT NULL)", [id])?;
        tx.execute("DELETE FROM records WHERE id = ?1", [id])?;
    }
    r.removidos = apagar.len();
    escrever_nomes_do_banco(tx, &p.plano, |t| p.motor.comprador_de(t))?;
    r.itens.extend(sincronizar_ordens(tx, a, &espaco)?);
    ordens::guardar_outros_cartoes(tx, &p.outros_cartoes, p.de, p.ate)?;
    conciliar(tx, a, &espaco, primeira, &comecaram, &mut r)?;
    Ok(r)
}

/// `update`/`conflict`: o lançamento fica com o que o plano decidiu; um conflito não aceito só guarda a versão nova
/// da Dinzo, para não perguntar de novo.
fn atualizar(tx: &Transaction, item: &Item, cats: &mut Categorias, r: &mut Resultado) -> Result<(), Erro> {
    let existente = item.existente.as_ref().unwrap();
    let vinculo = Vinculo::de_texto(existente.retrato.as_deref());
    if !item.selecionado {
        if let (Tipo::Conflito, Some(v)) = (item.tipo, &vinculo) {
            let novo = Vinculo {
                origem: item.origem.clone().unwrap(),
                aplicado: v.aplicado.clone(),
                sumiu: None,
            };
            tx.execute("UPDATE records SET dinzo_snapshot = ?1 WHERE id = ?2", (novo.texto(), existente.id))?;
        }
        return Ok(());
    }
    let (d, t) = (item.desejado.as_ref().unwrap(), item.transacao.as_ref().unwrap());
    let anteriores = vinculo.as_ref().map(|v| v.aplicado.tags.clone()).unwrap_or_default();
    let antes = Retrato::do_registro(existente, None, &anteriores);
    r.itens.push(format!(
        "~ {} {}: {} ({}dinzo {}, registro {})",
        d.data,
        d.titulo,
        mudancas(&antes, d),
        if item.tipo == Tipo::Conflito { "conflito aceito, " } else { "" },
        t.id,
        existente.id
    ));
    // Um reembolso parcial fica com a categoria da despesa (RefundLink).
    let parcial = existente.reembolso.as_deref().is_some_and(|l| l.contains("\"partial\":true")) && existente.valor.unwrap_or(0.0) > 0.0;
    let cat = if parcial {
        existente.categoria.clone().zip(existente.tipo_categoria)
    } else {
        cats.de(d.categoria.as_deref(), item.tipo_categoria.unwrap_or(motor::DESPESA))?
    };
    let retrato = Vinculo {
        origem: item.origem.clone().unwrap(),
        aplicado: d.clone(),
        sumiu: None,
    }
    .texto();
    tx.execute(
        "UPDATE records SET value = ?1, title = ?2, category_name = ?3, category_type = ?4, wallet_id = ?5, dinzo_id = ?6, dinzo_snapshot = ?7 WHERE id = ?8",
        (d.valor, &d.titulo, cat.as_ref().map(|c| c.0.clone()), cat.as_ref().map(|c| c.1), d.carteira, &t.id, &retrato, existente.id),
    )?;
    if antes.data != d.data {
        tx.execute("UPDATE records SET datetime = ?1 WHERE id = ?2", (meio_dia(&d.data), existente.id))?;
    }
    trocar_tags(tx, existente.id, &anteriores, &d.tags)?;
    r.atualizados += 1;
    Ok(())
}

/// `writeBankNames`: o nome que o banco escreveu nas notas de cada lançamento ligado do plano.
pub fn escrever_nomes_do_banco(tx: &Connection, plano: &Plano, comprador: impl Fn(&Transacao) -> Option<String>) -> Result<usize, Erro> {
    let mut n = 0;
    for item in &plano.itens {
        let (Some(r), Some(t)) = (&item.existente, &item.transacao) else { continue };
        if matches!(item.tipo, Tipo::Apagar | Tipo::Pulada) {
            continue;
        }
        let novas = motor::notas_com_banco(r.descricao.as_deref(), t, comprador(t).as_deref());
        if novas == r.descricao {
            continue;
        }
        tx.execute("UPDATE records SET description = ?1 WHERE id = ?2", (&novas, r.id))?;
        n += 1;
    }
    Ok(n)
}

/// `_syncBrokerOrders`.
fn sincronizar_ordens(tx: &Transaction, a: &ParaAplicar, espaco: &DoEspaco) -> Result<Vec<String>, Erro> {
    let p = a.preparado;
    if a.investimentos.is_empty() {
        return Ok(Vec::new());
    }
    let mut com_lancamentos: HashSet<String> = p.transacoes.iter().filter_map(|t| p.motor.banco_da_conta(Some(&t.conta))).collect();
    for r in ligados(tx)? {
        if let Some(b) = p.motor.banco_da_conta(Vinculo::de_texto(r.retrato.as_deref()).and_then(|v| v.origem.conta).as_deref()) {
            com_lancamentos.insert(b);
        }
    }
    let dd = DinheiroDoDia {
        bancos: &a.ctx.bancos,
        pessoas: &p.pessoas,
        enviados: Vec::new(),
        principal: a.ctx.espaco.clone(),
    };
    let pessoas: Vec<String> = if p.contas.is_empty() { vec![a.ctx.espaco.clone()] } else { espaco.pessoas_das_contas(&p.contas) };
    let mut achadas = Vec::new();
    let mut carteira_de = HashMap::new();
    for pessoa in pessoas {
        let quem = (pessoa != a.ctx.espaco).then_some(pessoa.as_str());
        let (Some(w), Some(desde)) = (dinheiro::carteira_investir(tx, quem)?, dinheiro::ajustado_desde(tx, quem)?) else { continue };
        carteira_de.insert(pessoa.clone(), w);
        let delas = if p.contas.is_empty() { a.investimentos.to_vec() } else { dd.da_pessoa(a.investimentos, &pessoa) };
        achadas.extend(ordens::ordens(&delas, &com_lancamentos, desde, |i| dd.e_dinheiro(i)));
    }
    if carteira_de.is_empty() {
        return Ok(Vec::new());
    }
    let principal = a.ctx.espaco.clone();
    ordens::sincronizar(tx, &achadas, |o| {
        carteira_de.get(&if p.contas.is_empty() { principal.clone() } else { p.pessoas.dona_da_posicao(&o.posicao) }).copied()
    })
}

/// O dinheiro do dia de cada pessoa, com os saldos que a Dinzo acabou de mandar.
fn conciliar(tx: &Transaction, a: &ParaAplicar, espaco: &DoEspaco, primeira: bool, comecaram: &HashMap<String, bool>, r: &mut Resultado) -> Result<(), Erro> {
    let p = a.preparado;
    let dd = DinheiroDoDia {
        bancos: &a.ctx.bancos,
        pessoas: &p.pessoas,
        enviados: a.ctx.enviados.clone(),
        principal: a.ctx.espaco.clone(),
    };
    let todos = dd.saldos(&p.contas, &p.posicoes, p.pessoas.varias().then_some(a.ctx.espaco.as_str()), a.hoje);
    if !todos.completo() {
        r.avisos.push(format!("Sem saldo de {}: o Investir não foi recalculado", todos.sem_saldo.join(", ")));
    }
    r.itens.push(linha_do_dinheiro(&todos));
    if p.contas.is_empty() {
        if todos.completo() {
            dinheiro::conciliar(tx, todos.dinheiro(), None, &p.pessoas.nome_de(PRINCIPAL), primeira.then(|| todos.gastavel()), a.hoje, &a.ctx.totais)?;
        }
        return Ok(());
    }
    if !dd.pode_dividir(&p.posicoes, !p.conexoes.is_empty()) {
        return Ok(());
    }
    for pessoa in espaco.pessoas_das_contas(&p.contas) {
        let s = dd.saldos(&p.contas, &p.posicoes, Some(&pessoa), a.hoje);
        if !s.completo() {
            continue;
        }
        let principal = pessoa == a.ctx.espaco;
        let comeco = if principal { primeira } else { !comecaram.get(&pessoa).copied().unwrap_or(true) };
        dinheiro::conciliar(
            tx,
            s.dinheiro(),
            (!principal).then_some(pessoa.as_str()),
            &p.pessoas.nome_de(&pessoa),
            comeco.then(|| s.gastavel()),
            a.hoje,
            &a.ctx.totais,
        )?;
    }
    Ok(())
}

fn linha_do_dinheiro(s: &Saldos) -> String {
    let caminho = if s.em_transito() > 0.0 { format!(" + a caminho {:.2}", s.em_transito()) } else { String::new() };
    format!(
        "Dinheiro {:.2} = bancos {:.2} + corretoras {:.2} + aplicações {:.2}{caminho} − cartões {:.2}",
        s.dinheiro(),
        s.banco,
        s.nas_corretoras,
        s.aplicado,
        s.cartoes
    )
}

/// `_fileAportes`: põe em Investimentos, na Dinzo, os aportes que ela guardou em outra categoria. Depois de gravar:
/// o lançamento não muda; o que falhar tenta de novo na próxima.
pub async fn arquivar_aportes(dinzo: &Dinzo, p: &Preparado) -> Vec<String> {
    let mut linhas = Vec::new();
    for (t, c) in p.motor.aportes_mal_arquivados(&p.transacoes) {
        let o_que = format!("{} {:.2} {}", t.data, t.valor, motor::titulo_limpo(&t.descricao));
        match dinzo.mudar_categoria(&t.id, Some(&c.id)).await {
            Ok(()) => linhas.push(format!("Dinzo: {o_que} → Investimentos/{}", c.titulo)),
            Err(e) => {
                tracing::warn!("Não deu para arquivar {} como aporte: {e}", t.id);
                linhas.push(format!("Dinzo: {o_que} ficou fora de Investimentos ({e})"));
            }
        }
    }
    linhas
}

#[cfg(test)]
mod testes {
    use super::*;
    use crate::dinzo::limite::Limitador;
    use crate::historico::registrando;
    use axum::http::StatusCode;
    use axum::response::IntoResponse;
    use axum::routing::{get, post};
    use std::sync::Arc;
    use std::sync::atomic::{AtomicBool, Ordering};

    /// Uma Dinzo falsa: duas contas, um cartão, três transações; [cair] faz as transações darem erro e [sumir]
    /// deixa a conta de luz de fora.
    async fn dinzo_falsa(cair: Arc<AtomicBool>, sumir: Arc<AtomicBool>) -> Dinzo {
        let rotas = axum::Router::new()
            .route("/v1/open-finance/connections", get(|| async { axum::Json(json!({"data": [{"id": "con1", "connector_name": "Nubank", "status": "UPDATED", "accounts": [{"id": "nu"}, {"id": "card"}]}]})) }))
            .route("/v1/accounts", get(|| async {
                axum::Json(json!({"data": [
                    {"id": "nu", "type": "BANK", "title": "Nu", "balance": 1000.0, "open_finance": {"connector_name": "Nubank"}},
                    {"id": "card", "type": "CREDIT", "title": "Cartão", "balance": 200.0, "open_finance": {"connector_name": "Nubank"}}
                ]}))
            }))
            .route("/v1/categories", get(|| async { axum::Json(json!({"data": [{"id": "super", "title": "Supermercado", "color_hex": "#123456"}, {"id": "luz", "title": "Luz", "parent_id": "moradia"}, {"id": "moradia", "title": "Moradia", "color_hex": "#654321"}]})) }))
            .route("/v1/investments", get(|| async { axum::Json(json!({"data": []})) }))
            .route("/mcp", post(|| async { axum::Json(json!({"result": {"structuredContent": {"investments": []}}})) }))
            .route(
                "/v1/transactions",
                get(move || {
                    let (cair, sumir) = (cair.clone(), sumir.clone());
                    async move {
                        if cair.load(Ordering::SeqCst) {
                            return (StatusCode::INTERNAL_SERVER_ERROR, "fora").into_response();
                        }
                        let hoje = Local::now().date_naive().format("%Y-%m-%d").to_string();
                        let mut data = vec![
                            json!({"id": "t1", "date": hoje, "type": "DEBIT", "amount": 50.0, "description": "MERCADO CENTRAL", "account_id": "card", "category_id": "super"}),
                            json!({"id": "t2", "date": hoje, "type": "DEBIT", "amount": 120.0, "description": "Conta de luz", "account_id": "nu", "category_id": "luz"}),
                            json!({"id": "t3", "date": hoje, "type": "CREDIT", "amount": 9.99, "description": "Estorno", "account_id": "card"}),
                        ];
                        if sumir.load(Ordering::SeqCst) {
                            data.remove(1);
                        }
                        axum::Json(json!({"data": data, "has_more": false})).into_response()
                    }
                }),
            );
        let ouvinte = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let base = format!("http://{}", ouvinte.local_addr().unwrap());
        tokio::spawn(async move { axum::serve(ouvinte, rotas).await.unwrap() });
        Dinzo::nova("chave".into(), base, Arc::new(Limitador::default()))
    }

    fn contexto() -> Contexto {
        Contexto {
            espaco: "eu".into(),
            config: Config::default(),
            pessoas_json: None,
            bancos: BancosDoDia::default(),
            totais: vec![],
            ultima: None,
            enviados: vec![],
        }
    }

    async fn sincronizar(con: &mut Connection, d: &Dinzo) -> Result<Resultado, String> {
        let ctx = contexto();
        let p = {
            let leitura = &*con;
            preparar(d, &ctx, false, false, |f| f(leitura)).await.map_err(|e| e.to_string())?
        };
        registrando(con, "Dinzo", |tx, reg| {
            reg.sem_automatico();
            aplicar(
                tx,
                &ParaAplicar {
                    preparado: &p,
                    ctx: &ctx,
                    investimentos: &[],
                    hoje: Local::now().date_naive(),
                },
            )
        })
        .map_err(|e| e.to_string())
    }

    fn banco() -> (tempfile::TempDir, Connection) {
        let (d, con) = crate::metodos::teste::banco();
        con.execute(
            "INSERT INTO wallets (name, is_default, is_predefined, sort_order, kind, initial_amount) VALUES ('Conta corrente', 1, 1, 0, 'normal', 0)",
            [],
        )
        .unwrap();
        (d, con)
    }

    #[tokio::test]
    async fn primeira_sincronizacao_cria_e_a_segunda_nao_muda_nada() {
        let (_d, mut con) = banco();
        let d = dinzo_falsa(Arc::new(AtomicBool::new(false)), Arc::new(AtomicBool::new(false))).await;
        let r = sincronizar(&mut con, &d).await.unwrap();
        assert_eq!(r.criados, 3, "{r:?}");
        let (titulo, valor, categoria): (String, f64, String) = con
            .query_row("SELECT title, value, category_name FROM records WHERE dinzo_id = 't1'", [], |x| Ok((x.get(0)?, x.get(1)?, x.get(2)?)))
            .unwrap();
        assert_eq!((titulo.as_str(), valor, categoria.as_str()), ("Mercado Central", -50.0, "Supermercado"));
        let tags: Vec<String> = {
            let mut st = con
                .prepare("SELECT tag_name FROM records_tags rt JOIN records r ON r.id = rt.record_id WHERE r.dinzo_id = 't1' ORDER BY tag_name")
                .unwrap();
            st.query_map([], |x| x.get(0)).unwrap().map(Result::unwrap).collect()
        };
        assert_eq!(tags, ["Crédito", "Nubank"]);
        // A subcategoria nasce com a mãe e o tom dela.
        let mae: Option<String> = con.query_row("SELECT parent_name FROM categories WHERE name = 'Luz'", [], |x| x.get(0)).unwrap();
        assert_eq!(mae.as_deref(), Some("Moradia"));
        // Primeira vez: a conta corrente começa no que dá para gastar (1000 − 200) e a Investir no resto (0).
        let w = dinheiro::carteiras(&con, None).unwrap();
        assert!(w.iter().any(|c| c.investir));
        let de_novo = sincronizar(&mut con, &d).await.unwrap();
        assert_eq!((de_novo.criados, de_novo.atualizados, de_novo.removidos), (0, 0, 0));
    }

    #[tokio::test]
    async fn dinzo_fora_no_meio_nao_deixa_nada_pela_metade() {
        let (_d, mut con) = banco();
        let cair = Arc::new(AtomicBool::new(true));
        let d = dinzo_falsa(cair, Arc::new(AtomicBool::new(false))).await;
        let antes: i64 = con.query_row("SELECT count(*) FROM records", [], |x| x.get(0)).unwrap();
        assert!(sincronizar(&mut con, &d).await.is_err());
        let depois: i64 = con.query_row("SELECT count(*) FROM records", [], |x| x.get(0)).unwrap();
        assert_eq!(antes, depois);
    }

    fn luz(con: &Connection) -> (Option<String>, Vec<String>) {
        let (id, retrato): (i64, Option<String>) = con
            .query_row("SELECT id, dinzo_snapshot FROM records WHERE dinzo_id = 't2'", [], |x| Ok((x.get(0)?, x.get(1)?)))
            .unwrap();
        let mut st = con.prepare("SELECT tag_name FROM records_tags WHERE record_id = ?1 ORDER BY tag_name").unwrap();
        let tags = st.query_map([id], |x| x.get(0)).unwrap().map(Result::unwrap).collect();
        (Vinculo::de_texto(retrato.as_deref()).unwrap().sumiu, tags)
    }

    #[tokio::test]
    async fn o_que_some_da_dinzo_fica_marcado_e_desmarca_quando_volta() {
        let (_d, mut con) = banco();
        let sumir = Arc::new(AtomicBool::new(false));
        let d = dinzo_falsa(Arc::new(AtomicBool::new(false)), sumir.clone()).await;
        sincronizar(&mut con, &d).await.unwrap();
        sumir.store(true, Ordering::SeqCst);
        let r = sincronizar(&mut con, &d).await.unwrap();
        assert_eq!(r.removidos, 0);
        assert!(r.avisos.iter().any(|a| a.contains("Sumiu da Dinzo") && a.contains("Conta de Luz")), "{r:?}");
        let hoje = Local::now().date_naive().format("%Y-%m-%d").to_string();
        let (sumiu, tags) = luz(&con);
        assert_eq!(sumiu.as_deref(), Some(hoje.as_str()));
        assert!(tags.contains(&catalogo::SUMIU.to_string()), "{tags:?}");
        // Na seguinte não avisa de novo: já está marcado.
        let de_novo = sincronizar(&mut con, &d).await.unwrap();
        assert!(!de_novo.avisos.iter().any(|a| a.contains("Sumiu da Dinzo")), "{de_novo:?}");
        sumir.store(false, Ordering::SeqCst);
        sincronizar(&mut con, &d).await.unwrap();
        let (sumiu, tags) = luz(&con);
        assert_eq!(sumiu, None);
        assert!(!tags.contains(&catalogo::SUMIU.to_string()), "{tags:?}");
    }
}
