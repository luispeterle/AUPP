//! A decisão de uma sincronização com a Dinzo (`dinzo-sync-engine.dart`): sem rede e sem banco. Recebe as
//! transações e os lançamentos já ligados, e diz o que criar, atualizar, apagar ou deixar para a pessoa decidir.
//! Porte fiel: mesmas regras, mesmos textos, os mesmos padrões (com o `\b` só ASCII, como no Dart).

use std::collections::{HashMap, HashSet};
use std::sync::LazyLock;

use chrono::NaiveDate;
use regex::Regex;
use serde_json::{Value, json};

use super::catalogo;
use super::config::{BancosDoDia, CORRETORAS_CRIPTO, Config};
use super::marcas;
use super::modelos::{Categoria, Conta, Transacao};
use super::titulo::titulo_pt_br;

/// Tipos de categoria, pelo índice que o app grava (`CategoryType`).
pub const DESPESA: i64 = 0;
pub const RECEITA: i64 = 1;
pub const INVESTIMENTO: i64 = 2;

/// Nomes de categoria do app (`Category`).
pub const SEM_CATEGORIA: &str = "Sem categoria";
pub const APORTE: &str = "Aporte";
pub const RESGATE: &str = "Resgate";
/// Tags do app (`MoneyAccounts.transferTag`, `People.otherPersonTag`).
pub const ENTRE_CONTAS: &str = "Entre contas";
pub const OUTRA_PESSOA: &str = "Outra pessoa";

fn rx(padrao: &str) -> Regex {
    Regex::new(&padrao.replace(r"\b", r"(?-u:\b)")).expect("padrão")
}

fn dia(texto: &str) -> NaiveDate {
    NaiveDate::parse_from_str(texto.get(..10).unwrap_or(texto), "%Y-%m-%d").unwrap_or_default()
}

/// Dias de [a] até [b] (`b.difference(a).inDays`).
fn dias(a: &str, b: &str) -> i64 {
    (dia(b) - dia(a)).num_days()
}

fn arredonda2(v: f64) -> f64 {
    (v * 100.0).round() / 100.0
}

/// `DinzoSnapshot`: os campos que a sincronização cuida num lançamento importado.
#[derive(Debug, Clone, PartialEq, Default)]
pub struct Retrato {
    pub titulo: String,
    pub valor: f64,
    /// "AAAA-MM-DD".
    pub data: String,
    pub categoria: Option<String>,
    pub carteira: Option<i64>,
    /// As tags da sincronização (banco e meio de pagamento), em ordem.
    pub tags: Vec<String>,
    pub conta: Option<String>,
    pub final_cartao: Option<String>,
}

impl Retrato {
    pub fn com_titulo(&self, t: &str) -> Retrato {
        Retrato { titulo: t.into(), ..self.clone() }
    }

    pub fn com_categoria(&self, c: Option<String>) -> Retrato {
        Retrato { categoria: c, ..self.clone() }
    }

    /// `sameFieldsAs`.
    pub fn mesmos_campos(&self, o: &Retrato) -> bool {
        self.titulo == o.titulo
            && (self.valor - o.valor).abs() < 0.005
            && self.data == o.data
            && self.categoria == o.categoria
            && self.carteira == o.carteira
            && mesmas_tags(&self.tags, &o.tags)
    }

    pub fn json(&self) -> Value {
        let mut j = json!({"t": self.titulo, "v": self.valor, "d": self.data, "c": self.categoria, "w": self.carteira, "g": self.tags, "a": self.conta});
        if let Some(k) = &self.final_cartao {
            j["k"] = k.clone().into();
        }
        j
    }

    pub fn de_json(j: &Value) -> Option<Retrato> {
        Some(Retrato {
            titulo: j["t"].as_str().unwrap_or("").into(),
            valor: j["v"].as_f64()?,
            data: j["d"].as_str()?.into(),
            categoria: j["c"].as_str().map(str::to_string),
            carteira: j["w"].as_i64(),
            tags: j["g"].as_array().map(|l| l.iter().filter_map(|t| t.as_str().map(str::to_string)).collect()).unwrap_or_default(),
            conta: j["a"].as_str().map(str::to_string),
            final_cartao: j["k"].as_str().map(str::to_string),
        })
    }

    /// `ofRecord`: o lançamento como está agora; das [sincronizadas], só as que ele ainda tem.
    pub fn do_registro(r: &Registro, conta: Option<String>, sincronizadas: &[String]) -> Retrato {
        let d = &r.data;
        Retrato {
            titulo: r.titulo.clone().unwrap_or_default(),
            valor: r.valor.unwrap_or(0.0),
            data: format!("{}-{}-{}", &d[0..4], &d[4..6], &d[6..8]),
            categoria: r.categoria.clone(),
            carteira: r.carteira,
            tags: sincronizadas.iter().filter(|t| r.tags.contains(t)).cloned().collect(),
            conta,
            final_cartao: None,
        }
    }
}

/// `sameTags`.
pub fn mesmas_tags(a: &[String], b: &[String]) -> bool {
    a.len() == b.len() && a.iter().all(|t| b.contains(t))
}

/// `DinzoLink`: o que a Dinzo dizia na última sincronização ([origem]) e o que foi escrito no lançamento ([aplicado]).
#[derive(Debug, Clone, PartialEq)]
pub struct Vinculo {
    pub origem: Retrato,
    pub aplicado: Retrato,
    /// O dia em que a transação sumiu da Dinzo: o lançamento fica, marcado para investigar.
    pub sumiu: Option<String>,
}

impl Vinculo {
    pub fn texto(&self) -> String {
        let mut j = json!({"src": self.origem.json(), "app": self.aplicado.json()});
        if let Some(dia) = &self.sumiu {
            j["gone"] = dia.as_str().into();
        }
        j.to_string()
    }

    pub fn de_texto(texto: Option<&str>) -> Option<Vinculo> {
        let j: Value = serde_json::from_str(texto.filter(|t| !t.is_empty())?).ok()?;
        Some(Vinculo {
            origem: Retrato::de_json(&j["src"])?,
            aplicado: Retrato::de_json(&j["app"])?,
            sumiu: j["gone"].as_str().map(str::to_string),
        })
    }

    /// Marcado como sumido em [dia]; um já marcado fica com o dia de antes.
    pub fn sumido(texto: Option<&str>, dia: &str) -> Option<String> {
        Vinculo::de_texto(texto).map(|v| {
            Vinculo {
                sumiu: v.sumiu.clone().or_else(|| Some(dia.to_string())),
                ..v
            }
            .texto()
        })
    }
}

/// `DinzoPlanKind`.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Tipo {
    Criar,
    Atualizar,
    Conflito,
    Apagar,
    Igual,
    Pulada,
}

/// `DinzoSkipReason`.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum Motivo {
    Escondida,
    EntreContas,
    Investimento,
    ParcelaSeguinte,
    IgnoradaPelaPessoa,
    ForaDosBancosDoDia,
}

/// O lançamento local já ligado a uma transação (o que o motor lê de `Record`).
#[derive(Debug, Clone, PartialEq, Default)]
pub struct Registro {
    pub id: i64,
    pub titulo: Option<String>,
    pub valor: Option<f64>,
    /// "AAAAMMDD" no fuso do lançamento (`Record.date`).
    pub data: String,
    pub categoria: Option<String>,
    pub tipo_categoria: Option<i64>,
    pub carteira: Option<i64>,
    pub tags: Vec<String>,
    pub dinzo_id: Option<String>,
    pub retrato: Option<String>,
    /// As notas (`description`) e o vínculo de reembolso (`refund_link`): a aplicação usa, o motor não.
    pub descricao: Option<String>,
    pub reembolso: Option<String>,
}

/// `DinzoPlanItem`.
#[derive(Debug, Clone, PartialEq)]
pub struct Item {
    pub tipo: Tipo,
    pub transacao: Option<Transacao>,
    pub origem: Option<Retrato>,
    pub desejado: Option<Retrato>,
    pub descricao: Option<String>,
    pub tipo_categoria: Option<i64>,
    pub existente: Option<Registro>,
    pub motivo: Option<Motivo>,
    pub selecionado: bool,
}

impl Item {
    pub fn novo(tipo: Tipo) -> Item {
        Item {
            tipo,
            transacao: None,
            origem: None,
            desejado: None,
            descricao: None,
            tipo_categoria: None,
            existente: None,
            motivo: None,
            selecionado: matches!(tipo, Tipo::Criar | Tipo::Atualizar | Tipo::Apagar),
        }
    }

    /// `needsReview`.
    pub fn precisa_revisao(&self) -> bool {
        self.tipo == Tipo::Conflito || (self.tipo == Tipo::Apagar && !self.sumiu() && !self.selecionado) || (self.selecionado && self.precisa_categoria())
    }

    /// A transação sumiu da Dinzo: o lançamento nunca é apagado por isso.
    pub fn sumiu(&self) -> bool {
        self.tipo == Tipo::Apagar && self.transacao.is_none()
    }

    /// `needsCategory`.
    pub fn precisa_categoria(&self) -> bool {
        matches!(self.tipo, Tipo::Criar | Tipo::Atualizar | Tipo::Conflito) && self.desejado.as_ref().and_then(|d| d.categoria.as_ref()).is_none()
    }
}

/// `DinzoSyncPlan`.
#[derive(Debug, Clone, PartialEq, Default)]
pub struct Plano {
    pub itens: Vec<Item>,
}

impl Plano {
    pub fn do_tipo(&self, tipo: Tipo) -> impl Iterator<Item = &Item> {
        self.itens.iter().filter(move |i| i.tipo == tipo)
    }

    /// `withoutReview`.
    pub fn sem_revisao(&self) -> Plano {
        Plano {
            itens: self.itens.iter().filter(|i| !i.precisa_revisao()).cloned().collect(),
        }
    }
}

/// `MoneyOnTheWay`.
#[derive(Debug, Clone, PartialEq)]
pub struct ACaminho {
    pub banco: String,
    pub produto: String,
    pub desde: NaiveDate,
    pub valor: f64,
    pub pessoa: Option<String>,
}

type Pessoa = Box<dyn Fn(Option<&str>) -> Option<String> + Send + Sync>;

/// As funções que o motor do Dart recebe por parâmetro.
pub struct Regras {
    /// `isDailyAccount`.
    pub conta_do_dia: Box<dyn Fn(&Conta) -> bool + Send + Sync>,
    /// `isDailyBank` (a chave de `BancosDoDia`).
    pub banco_do_dia: Box<dyn Fn(&str) -> bool + Send + Sync>,
    /// `isDailyProduct`.
    pub produto_do_dia: Box<dyn Fn(&str, &str) -> bool + Send + Sync>,
    /// `personOf`: nenhuma = a pessoa principal.
    pub pessoa_da_conta: Pessoa,
    /// `buyerOf`.
    pub comprador: Box<dyn Fn(Option<&str>, Option<&str>) -> Option<String> + Send + Sync>,
    /// `identifiersOf`.
    pub documentos_de: Box<dyn Fn(&str) -> Vec<String> + Send + Sync>,
}

impl Regras {
    /// As do app com [bancos] escolhidos e só a pessoa principal.
    pub fn com(bancos: BancosDoDia) -> Regras {
        let b1 = bancos.clone();
        let b2 = bancos.clone();
        Regras {
            conta_do_dia: Box::new(move |c| bancos.guarda_conta(c, None)),
            banco_do_dia: Box::new(move |chave| b1.do_dia(chave)),
            produto_do_dia: Box::new(move |chave, p| b2.guarda_produto(chave, p)),
            pessoa_da_conta: Box::new(|_| None),
            comprador: Box::new(|_, _| None),
            documentos_de: Box::new(|_| Vec::new()),
        }
    }
}

impl Default for Regras {
    fn default() -> Regras {
        Regras::com(BancosDoDia::default())
    }
}

static PAGAMENTO_DE_FATURA: LazyLock<Regex> =
    LazyLock::new(|| rx(r"(?i)^pagamento efetuado\||pagamento de fatura|pagto\.? fatura|pagamento recebido|inclus[aã]o de pagamento"));
static MOVIMENTO_DE_INVESTIMENTO: LazyLock<Regex> = LazyLock::new(|| {
    rx(
        r"(?i)valor (recebido|transferido) (de|para) investimentos|(aplica[cç][aã]o|resgate) (de |em |do )?(rdb|cdb|fundo|tesouro)|dinheiro (reservado|retirado)|(compra|venda) de renda vari[aá]vel",
    )
});
static PRODUTOS: LazyLock<Vec<(Regex, &str)>> = LazyLock::new(|| {
    vec![
        (rx(r"\b(cdb|rdb)\b"), "CDB"),
        (rx(r"\blci\b"), "LCI"),
        (rx(r"\blca\b"), "LCA"),
        (rx(r"tesouro"), "Tesouro"),
        (rx(r"\bfundos?\b"), "Fundo"),
        (rx(r"renda vari[aá]vel|\ba[cç][oõ]es\b|liq\.? bolsa"), "Ações"),
        (rx(r"cofrinho|caixinha|dinheiro (reservado|retirado|guardado)"), "Cofrinho"),
    ]
});
static ENVIADO: LazyLock<Regex> = LazyLock::new(|| rx(r"\bpix\b|\bted\b|\bdoc\b|\btef\b|transfer[eê]ncia"));
static APLICADO_AQUI: LazyLock<Regex> = LazyLock::new(|| rx(r"\baplic|\bresg"));
static LANCAMENTO_DE_CORRETORA: LazyLock<Regex> = LazyLock::new(|| {
    rx(
        r"(?i)liq\.? bolsa|tesouro direto|conta remunerada|dividendo|juros s(obre|/) ?capital|\bjcp\b|rendimento|amortiza[cç][aã]o|corretagem|cust[oó]dia|emolumento",
    )
});
static REEMBOLSO: LazyLock<Regex> = LazyLock::new(|| rx(r"(?i)^(reembolso|estorno|devolu[cç][aã]o) (de |do |da )?"));
static ESPACOS: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"\s+").unwrap());
static DIGITOS: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"[0-9]").unwrap());
static DOCUMENTO: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"^[\d.\-/ ]+$").unwrap());
static PALAVRAS_DE_TRANSFERENCIA: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r"^((reembolso|estorno|devolu[cç][aã]o) (de |do |da )?)?(pix (enviado|recebido)( para| de)?|transfer[eê]ncia (enviada|recebida)( pelo pix)?|pagamento com (qr )?pix|ted (enviada|recebida)|doc (enviado|recebido))\s*").unwrap()
});
static DOCUMENTO_NA_FRENTE: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"^[\d.\-/ ]+").unwrap());
static BOLETO: LazyLock<Regex> = LazyLock::new(|| rx(r"boleto|pagamento de conta|pagto\.? conta|pagamento de t[ií]tulo"));
static TRANSFERENCIA: LazyLock<Regex> = LazyLock::new(|| rx(r"transfer[eê]ncia|\bted\b|\bdoc\b"));
static DESCRITOR_DE_CARTAO: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"\s{2,}[a-z]{3}$").unwrap());
static C6_TAG: LazyLock<Regex> = LazyLock::new(|| rx(r"^(c6tag\b|[a-z]{3}\d[a-z\d]\d{2}-)"));
// A parcela no fim do nome ("VIDRACARIA 1/2"): a compra parcelada chega aqui inteira, num lançamento só.
static PARCELA_NO_FIM: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"\s+\d{1,2}/\d{1,2}$").unwrap());
// Quem processou o pagamento na frente da loja ("MP *NUVEMSHOP", "Jim.Com* Loja").
static PROCESSADORA: LazyLock<Regex> =
    LazyLock::new(|| rx(r"(?i)^(mp|ec|pg|jim\.com|infpay|paygo|kiwify|hbl|asa|ebn|ebw|dl|htm|zp|pag|sumup|iz|amazonmktplc)\s?\*\s*"));
// Cada anúncio do Facebook vem com um código diferente ("FACEBK *1A2B3C4D82").
static ANUNCIO_FACEBOOK: LazyLock<Regex> = LazyLock::new(|| rx(r"(?i)^facebk\s?\*"));
// Um documento na frente do nome ("12.345.678 FULANA", MEI): seis números ou mais, para "99 Taxi" ficar.
static DOCUMENTO_NO_NOME: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"^\d[\d.\-/]*\s+").unwrap());
// Um código colado no nome ("LOJA01234").
static CODIGO_COLADO: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"(\p{L})\d{3,}\b").unwrap());
static C6_INVESTIMENTO: LazyLock<Regex> = LazyLock::new(|| rx(r"\bcdb\b"));

/// Os textos da transação: o que a Dinzo mostra e o que o banco escreveu (`_texts`).
fn textos(tx: &Transacao) -> Vec<&str> {
    let mut t = vec![tx.descricao.as_str()];
    if let Some(o) = &tx.descricao_original {
        t.push(o);
    }
    t
}

fn le_como_investimento(tx: &Transacao) -> bool {
    textos(tx).iter().any(|t| MOVIMENTO_DE_INVESTIMENTO.is_match(t))
}

/// `_productMoved`.
fn produto_movido(descricao: &str) -> Option<&'static str> {
    let texto = descricao.to_lowercase();
    PRODUTOS.iter().find(|(p, _)| p.is_match(&texto)).map(|(_, n)| *n)
}

/// `_productOf`.
fn produto_de(tx: &Transacao) -> Option<&'static str> {
    textos(tx).into_iter().find_map(produto_movido)
}

/// `cleanTitle`: "Tipo|Contraparte" fica a contraparte; espaços juntados.
pub fn titulo_limpo(descricao: &str) -> String {
    let partes: Vec<&str> = descricao.split('|').collect();
    let titulo = if partes.len() > 1 && !partes.last().unwrap().trim().is_empty() { partes.last().unwrap() } else { descricao };
    ESPACOS.replace_all(titulo, " ").trim().to_string()
}

/// `merchantKey`: minúsculas, sem números.
pub fn chave_da_loja(descricao: &str) -> String {
    let t = titulo_limpo(descricao).to_lowercase();
    let t = DIGITOS.replace_all(&t, "");
    ESPACOS.replace_all(&t, " ").trim().to_string()
}

/// `counterparty`: quem mandou ou recebeu o dinheiro, em minúsculas.
pub fn contraparte(descricao: &str) -> String {
    let p = titulo_limpo(descricao).to_lowercase();
    let p = PALAVRAS_DE_TRANSFERENCIA.replacen(&p, 1, "");
    let p = DOCUMENTO_NA_FRENTE.replacen(&p, 1, "");
    p.trim().to_string()
}

fn normalizado(s: &str) -> String {
    ESPACOS.replace_all(&s.to_lowercase(), " ").trim().to_string()
}

/// `_purchaseKey`.
fn chave_da_compra(tx: &Transacao) -> String {
    normalizado(tx.descricao_original.as_deref().unwrap_or(&tx.descricao))
}

/// `isLaterInstallmentOf`.
pub fn parcela_seguinte_de(primeira: &Transacao, tx: &Transacao) -> bool {
    let n = primeira.parcelas.unwrap_or(0);
    if tx.conta != primeira.conta
        || tx.parcelas != Some(n)
        || chave_da_compra(tx) != chave_da_compra(primeira)
        || (tx.valor - primeira.valor).abs() > 0.01 * (n - 1) as f64 + 0.001
    {
        return false;
    }
    let passos = tx.parcela_atual.unwrap_or(0) - 1;
    let d = dias(&primeira.data, &tx.data);
    d > 0 && d >= 28 * passos - 28 && d <= 31 * passos + 20
}

/// `installmentTotal`: a parcela ainda não vista vale a conhecida mais próxima antes dela (ou a primeira depois).
pub fn total_parcelado(primeira: &Transacao, conhecidas: &HashMap<i64, f64>) -> f64 {
    let mut ks: Vec<i64> = conhecidas.keys().copied().collect();
    ks.sort();
    let mut total = primeira.valor;
    for k in 2..=primeira.parcelas.unwrap_or(0) {
        let antes: Vec<i64> = ks.iter().copied().filter(|x| *x <= k).collect();
        total += conhecidas[antes.last().unwrap_or(&ks[0])];
    }
    arredonda2(total)
}

/// `bankName`: o que o próprio banco escreveu, antes de qualquer renomeação.
pub fn nome_no_banco(tx: &Transacao) -> Option<String> {
    let nome = ESPACOS.replace_all(tx.descricao_original.as_deref().unwrap_or(&tx.descricao), " ").trim().to_string();
    (!nome.is_empty()).then_some(nome)
}

pub const PREFIXO_BANCO: &str = "No banco: ";
pub const PREFIXO_CARTAO: &str = "Cartão final ";
pub const PREFIXO_COMPRADOR: &str = "Compra de: ";

/// `notesWithBankName`: as linhas que são da sincronização ("No banco: …", "Cartão final …", "Compra de: …"); o
/// resto das notas nunca é mexido.
pub fn notas_com_banco(notas: Option<&str>, tx: &Transacao, comprador: Option<&str>) -> Option<String> {
    let nome = nome_no_banco(tx);
    let cartao = tx.cartao.as_deref().map(str::trim);
    let mut linhas: Vec<String> = match notas {
        Some(n) if !n.trim().is_empty() => n.split('\n').map(str::to_string).collect(),
        _ => Vec::new(),
    };
    let por = |linhas: &mut Vec<String>, prefixo: &str, linha: String, depois: Option<isize>| {
        if let Some(i) = linhas.iter().position(|l| l.starts_with(prefixo)) {
            linhas[i] = linha;
        } else if let Some(d) = depois.filter(|d| *d >= 0) {
            linhas.insert(d as usize + 1, linha);
        } else {
            linhas.push(linha);
        }
    };
    let posicao = |linhas: &Vec<String>, prefixo: &str| linhas.iter().position(|l| l.starts_with(prefixo)).map(|i| i as isize).unwrap_or(-1);
    if let Some(n) = nome {
        por(&mut linhas, PREFIXO_BANCO, format!("{PREFIXO_BANCO}{n}"), None);
    }
    if let Some(c) = cartao.filter(|c| !c.is_empty()) {
        let depois = posicao(&linhas, PREFIXO_BANCO);
        por(&mut linhas, PREFIXO_CARTAO, format!("{PREFIXO_CARTAO}{c}"), Some(depois));
    }
    match comprador {
        Some(b) => {
            let depois = posicao(&linhas, PREFIXO_CARTAO);
            por(&mut linhas, PREFIXO_COMPRADOR, format!("{PREFIXO_COMPRADOR}{b}"), Some(depois));
        }
        None => linhas.retain(|l| !l.starts_with(PREFIXO_COMPRADOR)),
    }
    if linhas.is_empty() { notas.map(str::to_string) } else { Some(linhas.join("\n")) }
}

/// O nome sem o que o banco põe em volta da loja: a processadora do pagamento, a loja repetida ("CLARO
/// FLEX*CLARO FLEX") e códigos colados.
fn sem_sujeira(titulo: &str) -> String {
    if ANUNCIO_FACEBOOK.is_match(titulo) {
        return "Anúncio Facebook".into();
    }
    let t = PROCESSADORA.replacen(titulo.trim(), 1, "");
    let t = match t.split_once('*') {
        Some((a, b)) if a.trim().eq_ignore_ascii_case(b.trim()) => a.trim().to_string(),
        _ => t.into_owned(),
    };
    let t = CODIGO_COLADO.replace_all(&t, "$1").trim().to_string();
    let t = match DOCUMENTO_NO_NOME.find(&t) {
        Some(m) if m.as_str().chars().filter(char::is_ascii_digit).count() >= 6 && m.end() < t.len() => t[m.end()..].to_string(),
        _ => t,
    };
    if t.is_empty() { titulo.to_string() } else { t }
}

/// `tidyTitle`: com maiúsculas de título e sem a loja que o logo já diz nem o que o banco põe em volta.
pub fn titulo_arrumado(titulo: &str, texto_do_banco: Option<&str>) -> String {
    titulo_pt_br(&marcas::sem_marca(&sem_sujeira(titulo), texto_do_banco))
}

/// O nome curto do banco de uma conta (`_bankName`).
pub fn nome_do_banco(conta: &Conta) -> String {
    match &conta.banco {
        None => conta.titulo.clone(),
        Some(c) => catalogo::banco_em(c).map(|t| t.nome.to_string()).unwrap_or_else(|| c.clone()),
    }
}

/// O motor (`DinzoSyncEngine`): as regras fixas, e o que [plano] descobre sobre o lote de transações.
pub struct Motor {
    pub config: Config,
    pub contas: HashMap<String, Conta>,
    pub categorias: HashMap<String, Categoria>,
    pub carteira_padrao: Option<i64>,
    pub carteira_investir: Option<i64>,
    pub aportes_desde: Option<NaiveDate>,
    pub carteira_padrao_de: HashMap<String, i64>,
    pub carteira_investir_de: HashMap<String, Option<i64>>,
    pub aportes_desde_de: HashMap<String, Option<NaiveDate>>,
    pub regras: Regras,
    pagamentos_de_fatura: HashSet<String>,
    aportes: HashMap<String, Option<String>>,
    ordens: HashMap<String, String>,
    movimentos_fora: HashSet<String>,
    reembolsados: HashMap<String, Transacao>,
    totais_parcelados: HashMap<String, f64>,
}

impl Motor {
    pub fn novo(config: Config, contas: Vec<Conta>, categorias: Vec<Categoria>, carteira_padrao: Option<i64>) -> Motor {
        Motor {
            config,
            contas: contas.into_iter().map(|c| (c.id.clone(), c)).collect(),
            categorias: categorias.into_iter().map(|c| (c.id.clone(), c)).collect(),
            carteira_padrao,
            carteira_investir: None,
            aportes_desde: None,
            carteira_padrao_de: HashMap::new(),
            carteira_investir_de: HashMap::new(),
            aportes_desde_de: HashMap::new(),
            regras: Regras::default(),
            pagamentos_de_fatura: HashSet::new(),
            aportes: HashMap::new(),
            ordens: HashMap::new(),
            movimentos_fora: HashSet::new(),
            reembolsados: HashMap::new(),
            totais_parcelados: HashMap::new(),
        }
    }

    fn pessoa(&self, conta: &str) -> Option<String> {
        (self.regras.pessoa_da_conta)(Some(conta))
    }

    /// `buyerNameOf`.
    pub fn comprador_de(&self, tx: &Transacao) -> Option<String> {
        (self.regras.comprador)(Some(&tx.conta), tx.cartao.as_deref().map(str::trim))
    }

    /// `toInvestWalletFor`.
    pub fn carteira_investir_de_tx(&self, tx: &Transacao) -> Option<i64> {
        match self.pessoa(&tx.conta) {
            None => self.carteira_investir,
            Some(p) => self.carteira_investir_de.get(&p).copied().flatten(),
        }
    }

    fn conta_bancaria(&self, id: &str) -> Option<&Conta> {
        self.contas.get(id).filter(|c| !c.cartao())
    }

    fn do_dia(&self, tx: &Transacao) -> bool {
        self.conta_bancaria(&tx.conta).is_some_and(|c| (self.regras.conta_do_dia)(c))
    }

    /// `_inBank`: o banco movendo dinheiro entre a conta e o que ele mesmo guarda.
    fn no_banco(&self, tx: &Transacao) -> bool {
        if le_como_investimento(tx) {
            return true;
        }
        let ts: Vec<String> = textos(tx).iter().map(|t| t.to_lowercase()).collect();
        if ts.iter().any(|t| ENVIADO.is_match(t)) {
            return false;
        }
        ts.iter().any(|t| produto_movido(t).is_some() || APLICADO_AQUI.is_match(t))
    }

    /// `_staysInBank`.
    fn fica_no_banco(&self, tx: &Transacao) -> bool {
        if !self.no_banco(tx) {
            return false;
        }
        let (Some(conta), Some(produto)) = (self.contas.get(&tx.conta), produto_de(tx)) else { return true };
        (self.regras.produto_do_dia)(&BancosDoDia::chave(&nome_do_banco(conta), self.pessoa(&conta.id).as_deref()), produto)
    }

    /// `onTheWayIn`.
    pub fn a_caminho(&self, transacoes: &[Transacao]) -> Vec<ACaminho> {
        transacoes
            .iter()
            .filter(|tx| {
                !tx.projetada
                    && tx.debito()
                    && self.investimento(tx)
                    && self.do_dia(tx)
                    && matches!(produto_de(tx), Some("Tesouro" | "Ações" | "CDB"))
                    && self.fica_no_banco(tx)
            })
            .map(|tx| ACaminho {
                banco: nome_do_banco(&self.contas[&tx.conta]),
                produto: produto_de(tx).unwrap().into(),
                desde: dia(&tx.data),
                valor: tx.valor,
                pessoa: self.pessoa(&tx.conta),
            })
            .collect()
    }

    /// `isBillPayment`.
    pub fn pagamento_de_fatura(&self, tx: &Transacao) -> bool {
        self.pagamentos_de_fatura.contains(&tx.id) || textos(tx).iter().any(|t| PAGAMENTO_DE_FATURA.is_match(t))
    }

    /// `isOwnTransfer`: entre as contas da própria pessoa (a contraparte é um dos documentos dela).
    pub fn entre_contas(&self, tx: &Transacao) -> bool {
        if self.pagamento_de_fatura(tx) {
            return false;
        }
        let texto = format!("{} {}", tx.descricao, tx.descricao_original.as_deref().unwrap_or("")).to_lowercase();
        let mut partes = vec![contraparte(&tx.descricao)];
        if let Some(o) = &tx.descricao_original {
            partes.push(contraparte(o));
        }
        let documentos = match self.pessoa(&tx.conta) {
            None => self.config.meus_documentos.clone(),
            Some(p) => (self.regras.documentos_de)(&p),
        };
        for id in documentos {
            let agulha = id.trim().to_lowercase();
            if agulha.is_empty() {
                continue;
            }
            // Documento pode estar em qualquer lugar; nome tem de abrir a contraparte.
            if DOCUMENTO.is_match(&agulha) {
                if texto.contains(&agulha) {
                    return true;
                }
            } else if partes.iter().any(|p| p.starts_with(&agulha)) {
                return true;
            }
        }
        false
    }

    /// `skipReason`.
    pub fn motivo_para_pular(&self, tx: &Transacao) -> Option<Motivo> {
        if self.config.ignoradas.contains(&tx.id) {
            return Some(Motivo::IgnoradaPelaPessoa);
        }
        if self.aporte(tx) {
            return None;
        }
        if tx.escondida {
            return Some(Motivo::Escondida);
        }
        if self.pagamento_de_fatura(tx) {
            return Some(Motivo::EntreContas);
        }
        if self.investimento(tx) {
            return Some(Motivo::Investimento);
        }
        if self.fora_dos_bancos_do_dia(tx)
            && (self.entre_contas(tx) || self.movimentos_fora.contains(&tx.id) || textos(tx).iter().any(|t| LANCAMENTO_DE_CORRETORA.is_match(t)))
        {
            return Some(Motivo::ForaDosBancosDoDia);
        }
        if tx.parcelada() && tx.parcela_atual.unwrap_or(0) > 1 {
            return Some(Motivo::ParcelaSeguinte);
        }
        if self.reembolsados.get(&tx.id).is_some_and(|d| d.escondida) {
            return Some(Motivo::Escondida);
        }
        None
    }

    /// `isInvestment`.
    pub fn investimento(&self, tx: &Transacao) -> bool {
        if self.contas.get(&tx.conta).is_some_and(Conta::cartao) {
            return false;
        }
        le_como_investimento(tx) || self.arquivada_em_investimentos(tx)
    }

    fn arquivada_em_investimentos(&self, tx: &Transacao) -> bool {
        let mut id = tx.categoria.clone();
        while let Some(i) = id {
            let Some(c) = self.categorias.get(&i) else { return false };
            if c.pai.is_none() {
                return e_investimentos(c);
            }
            id = c.pai.clone();
        }
        false
    }

    /// `misfiledAportes`: aportes e resgates que a Dinzo guardou em outra categoria, com a subcategoria de
    /// Investimentos que serve.
    pub fn aportes_mal_arquivados<'a>(&self, transacoes: &'a [Transacao]) -> Vec<(&'a Transacao, Categoria)> {
        let sob = |titulo: &str| {
            self.categorias
                .values()
                .find(|c| c.titulo == titulo && c.pai.as_ref().and_then(|p| self.categorias.get(p)).is_some_and(e_investimentos))
                .cloned()
        };
        let (entra, volta) = (sob("Aplicação"), sob("Retirada"));
        transacoes
            .iter()
            .filter(|tx| !tx.projetada && self.aporte(tx) && !self.arquivada_em_investimentos(tx))
            .filter_map(|tx| if tx.debito() { entra.clone() } else { volta.clone() }.map(|c| (tx, c)))
            .collect()
    }

    /// `isAporte`.
    pub fn aporte(&self, tx: &Transacao) -> bool {
        self.aportes.contains_key(&tx.id) || self.ordens.contains_key(&tx.id)
    }

    /// `aporteBankOf`.
    pub fn banco_do_aporte(&self, tx: &Transacao) -> Option<String> {
        self.aportes.get(&tx.id).cloned().flatten()
    }

    /// `bankOfAccount`.
    pub fn banco_da_conta(&self, conta: Option<&str>) -> Option<String> {
        conta.and_then(|c| self.contas.get(c)).map(nome_do_banco)
    }

    /// `isOutsideAccount`.
    pub fn conta_de_fora(&self, conta: &str) -> bool {
        self.conta_bancaria(conta).is_some_and(|c| !(self.regras.conta_do_dia)(c))
    }

    /// `isOutsideDailyBanks`.
    pub fn fora_dos_bancos_do_dia(&self, tx: &Transacao) -> bool {
        self.conta_de_fora(&tx.conta)
    }

    /// `_findMovesOutside`.
    fn achar_movimentos_fora(&mut self, transacoes: &[Transacao]) {
        let reais: Vec<&Transacao> = transacoes.iter().filter(|t| !t.projetada).collect();
        let mut achados = HashSet::new();
        for tx in &reais {
            if tx.escondida || !self.fora_dos_bancos_do_dia(tx) {
                continue;
            }
            let outro = reais.iter().any(|t| {
                t.conta != tx.conta
                    && self.conta_bancaria(&t.conta).is_some()
                    && t.debito() != tx.debito()
                    && (t.valor - tx.valor).abs() < 0.005
                    && dias(&tx.data, &t.data).abs() <= 3
                    && !self.pagamento_de_fatura(t)
                    && !self.investimento(t)
                    && (t.escondida || self.entre_contas(t) || self.fora_dos_bancos_do_dia(t))
            });
            if outro {
                achados.insert(tx.id.clone());
            }
        }
        self.movimentos_fora = achados;
    }

    /// `_findAportes`: ordens executadas e dinheiro que sai dos bancos do dia para investir (ou volta).
    fn achar_aportes(&mut self, transacoes: &[Transacao], registrados: &HashSet<String>) {
        let mut aportes = HashMap::new();
        let mut ordens = HashMap::new();
        let reais: Vec<&Transacao> = transacoes.iter().filter(|t| !t.projetada).collect();
        let mesmo_dinheiro = |a: &Transacao, b: &Transacao| a.debito() != b.debito() && (a.valor - b.valor).abs() < 0.005 && dias(&b.data, &a.data).abs() <= 3;
        let voltou: HashSet<String> = self.reembolsados.keys().cloned().chain(self.reembolsados.values().map(|d| d.id.clone())).collect();
        for tx in &reais {
            if self.carteira_investir_de_tx(tx).is_none() {
                continue;
            }
            if self.conta_bancaria(&tx.conta).is_none() || self.pagamento_de_fatura(tx) || voltou.contains(&tx.id) {
                continue;
            }
            let desde = match self.pessoa(&tx.conta) {
                None => self.aportes_desde,
                Some(p) => self.aportes_desde_de.get(&p).copied().flatten(),
            };
            let conta = desde.is_none_or(|d| tx.data.as_str() >= d.format("%Y-%m-%d").to_string().as_str()) || registrados.contains(&tx.id);
            if let Some(produto) = self.ordem_de(tx) {
                if conta {
                    ordens.insert(tx.id.clone(), produto.to_string());
                }
                continue;
            }
            let la = self.banco_de_fora_citado(tx);
            // Dinheiro mandado a uma corretora de cripto compra cripto, seja qual for a categoria na Dinzo.
            let cripto = la.as_deref().is_some_and(|b| CORRETORAS_CRIPTO.contains(&b));
            if !self.do_dia(tx) || !(cripto || self.investimento(tx)) || self.no_banco(tx) || textos(tx).iter().any(|t| LANCAMENTO_DE_CORRETORA.is_match(t)) {
                continue;
            }
            // O outro lado está em outra conta própria: o dinheiro mudou de banco.
            if reais.iter().any(|t| t.conta != tx.conta && self.conta_bancaria(&t.conta).is_some() && mesmo_dinheiro(t, tx)) {
                continue;
            }
            if la.is_some() && !cripto {
                continue;
            }
            if conta {
                aportes.insert(tx.id.clone(), la);
            }
        }
        self.aportes = aportes;
        self.ordens = ordens;
    }

    /// `orderOf`: o produto que a ordem compra ou vende; nenhum se não é ordem.
    pub fn ordem_de(&self, tx: &Transacao) -> Option<&'static str> {
        let conta = self.conta_bancaria(&tx.conta)?;
        if !self.no_banco(tx) {
            return None;
        }
        let produto = produto_de(tx)?;
        let do_dia = (self.regras.produto_do_dia)(&BancosDoDia::chave(&nome_do_banco(conta), self.pessoa(&conta.id).as_deref()), produto);
        (!do_dia).then_some(produto)
    }

    /// `_outsideBankNamedIn`.
    fn banco_de_fora_citado(&self, tx: &Transacao) -> Option<String> {
        for texto in textos(tx) {
            if let Some(banco) = catalogo::banco_em(&contraparte(texto)) {
                if !(self.regras.banco_do_dia)(&BancosDoDia::chave(banco.nome, self.pessoa(&tx.conta).as_deref())) {
                    return Some(banco.nome.to_string());
                }
            }
        }
        None
    }

    /// `_findInstallmentTotals`.
    fn achar_totais_parcelados(&mut self, transacoes: &[Transacao]) {
        let reais: Vec<&Transacao> = transacoes.iter().filter(|t| !t.projetada && t.parcelada()).collect();
        let seguintes: Vec<&Transacao> = reais.iter().copied().filter(|t| t.parcela_atual.unwrap_or(0) > 1).collect();
        let mut totais = HashMap::new();
        for primeira in &reais {
            if primeira.parcela_atual != Some(1) || primeira.parcelas.unwrap_or(0) < 2 {
                continue;
            }
            let mut conhecidas = HashMap::new();
            let mut ambigua = false;
            for tx in &seguintes {
                if !parcela_seguinte_de(primeira, tx) {
                    continue;
                }
                let k = tx.parcela_atual.unwrap();
                if conhecidas.contains_key(&k) {
                    ambigua = true;
                }
                conhecidas.insert(k, tx.valor);
            }
            if conhecidas.is_empty() || ambigua {
                continue;
            }
            totais.insert(primeira.id.clone(), total_parcelado(primeira, &conhecidas));
        }
        self.totais_parcelados = totais;
    }

    /// `_findBillPaymentPairs`: crédito no cartão e débito do mesmo valor numa conta, até 3 dias.
    fn achar_pagamentos_de_fatura(&mut self, transacoes: &[Transacao]) {
        let mut pares = HashSet::new();
        let cartao = |t: &Transacao| self.contas.get(&t.conta).is_some_and(Conta::cartao);
        let debitos: Vec<&Transacao> = transacoes.iter().filter(|t| t.debito() && !cartao(t)).collect();
        for credito in transacoes {
            if credito.debito() || !cartao(credito) {
                continue;
            }
            for debito in &debitos {
                if pares.contains(&debito.id) || (debito.valor - credito.valor).abs() >= 0.005 || dias(&credito.data, &debito.data).abs() > 3 {
                    continue;
                }
                pares.insert(credito.id.clone());
                pares.insert(debito.id.clone());
                break;
            }
        }
        self.pagamentos_de_fatura = pares;
    }

    /// `_findRefunds`: cada reembolso com o débito que ele desfaz (mesma conta, valor e descrição, até 7 dias antes).
    fn achar_reembolsos(&mut self, transacoes: &[Transacao]) {
        let mut reembolsados = HashMap::new();
        let mut usados = HashSet::new();
        for credito in transacoes {
            if credito.debito() || credito.projetada {
                continue;
            }
            let Some(prefixo) = REEMBOLSO.find(&credito.descricao) else { continue };
            let desfeito = normalizado(&credito.descricao[prefixo.end()..]);
            for debito in transacoes {
                if !debito.debito()
                    || debito.projetada
                    || usados.contains(&debito.id)
                    || debito.conta != credito.conta
                    || (debito.valor - credito.valor).abs() >= 0.005
                {
                    continue;
                }
                let d = dias(&debito.data, &credito.data);
                if !(0..=7).contains(&d) || normalizado(&debito.descricao) != desfeito {
                    continue;
                }
                usados.insert(debito.id.clone());
                reembolsados.insert(credito.id.clone(), debito.clone());
                break;
            }
        }
        self.reembolsados = reembolsados;
    }

    /// `categoryTypeOf`.
    pub fn tipo_de_categoria(&self, tx: &Transacao) -> i64 {
        if self.aporte(tx) {
            INVESTIMENTO
        } else if tx.debito() {
            DESPESA
        } else {
            RECEITA
        }
    }

    /// `resolveCategory`: a categoria da Dinzo como está; uma regra da loja ou um mapeamento ganham dela.
    pub fn categoria_de(&self, tx: &Transacao) -> String {
        if self.aporte(tx) {
            return if tx.debito() { APORTE } else { RESGATE }.into();
        }
        if let Some(c) = self.config.regras_das_lojas.get(&chave_da_loja(&tx.descricao)).and_then(|r| r.categoria.clone()) {
            return c;
        }
        let tipo = self.tipo_de_categoria(tx);
        let mut id = tx.categoria.clone();
        while let Some(i) = id {
            if let Some(m) = self.config.mapa_de_categorias.get(&Config::chave_da_categoria(&i, tipo)) {
                return m.clone();
            }
            id = self.categorias.get(&i).and_then(|c| c.pai.clone());
        }
        tx.categoria
            .as_ref()
            .and_then(|c| self.categorias.get(c))
            .map(|c| c.titulo.clone())
            .unwrap_or_else(|| SEM_CATEGORIA.into())
    }

    /// `bankTag`.
    pub fn tag_do_banco(&self, tx: &Transacao) -> Option<String> {
        self.contas.get(&tx.conta).map(nome_do_banco)
    }

    /// `methodTag`: como o dinheiro andou.
    pub fn tag_do_meio(&self, tx: &Transacao) -> Option<String> {
        let conta = self.contas.get(&tx.conta)?;
        if conta.cartao() {
            return Some("Crédito".into());
        }
        let texto = format!("{} {}", tx.descricao, tx.descricao_original.as_deref().unwrap_or("")).to_lowercase();
        if texto.contains("pix") {
            return Some("Pix".into());
        }
        if BOLETO.is_match(&texto) {
            return Some("Boleto".into());
        }
        if TRANSFERENCIA.is_match(&texto) {
            return Some("Transferência".into());
        }
        let conector = conta.banco.as_ref()?;
        if catalogo::banco_em(conector).map(|t| t.nome) == Some("C6") {
            return meio_no_c6(tx);
        }
        tx.debito().then(|| "Débito".into())
    }

    /// `syncedTagsFor`.
    pub fn tags_sincronizadas(&self, tx: &Transacao) -> Vec<String> {
        let mut tags: Vec<String> = [
            self.tag_do_banco(tx),
            // Ordem não é paga com nada: o banco lê como débito.
            (!self.ordens.contains_key(&tx.id)).then(|| self.tag_do_meio(tx)).flatten(),
            // Aporte tem um lado só: nada a anular.
            (self.entre_contas(tx) && !self.aporte(tx)).then(|| ENTRE_CONTAS.to_string()),
            self.comprador_de(tx).map(|_| OUTRA_PESSOA.to_string()),
        ]
        .into_iter()
        .flatten()
        .collect();
        tags.sort();
        tags
    }

    /// `parentTitles`.
    pub fn titulos_dos_pais(&self) -> HashMap<String, String> {
        self.categorias
            .values()
            .filter_map(|c| Some((c.titulo.clone(), self.categorias.get(c.pai.as_ref()?)?.titulo.clone())))
            .collect()
    }

    /// `resolveWallet`.
    pub fn carteira_de(&self, tx: &Transacao) -> Option<i64> {
        if self.aporte(tx) {
            return self.carteira_investir_de_tx(tx);
        }
        if let Some(p) = self.pessoa(&tx.conta) {
            return self.carteira_padrao_de.get(&p).copied();
        }
        self.config.regras_das_lojas.get(&chave_da_loja(&tx.descricao)).and_then(|r| r.carteira).or(self.carteira_padrao)
    }

    /// `titleFor`.
    pub fn titulo_de(&self, tx: &Transacao) -> String {
        let cru = self.titulo_cru(tx);
        let cru = if tx.parcelas.is_some() { PARCELA_NO_FIM.replace(&cru, "").into_owned() } else { cru };
        titulo_arrumado(&cru, nome_no_banco(tx).as_deref())
    }

    fn titulo_cru(&self, tx: &Transacao) -> String {
        let renomeada = tx.descricao_original.as_ref().is_some_and(|o| *o != tx.descricao);
        let propria = self.contas.get(&tx.conta);
        if let (Some(produto), Some(conta), false) = (self.ordens.get(&tx.id), propria, renomeada) {
            let verbo = if tx.debito() {
                "Compra"
            } else if produto == "Ações" {
                "Venda"
            } else {
                "Resgate"
            };
            return format!("{verbo} de {produto} no {}", nome_do_banco(conta));
        }
        if let (true, Some(conta), false) = (self.aporte(tx), propria, renomeada) {
            let aqui = nome_do_banco(conta);
            return match self.banco_do_aporte(tx) {
                None if tx.debito() => format!("Aporte do {aqui}"),
                None => format!("Resgate para o {aqui}"),
                Some(la) if tx.debito() => format!("Aporte do {aqui} para o {la}"),
                Some(la) => format!("Resgate do {la} para o {aqui}"),
            };
        }
        let titulo = titulo_limpo(&tx.descricao);
        let so_o_meio = match titulo.to_lowercase().as_str() {
            "pix" => Some(("Pix", false)),
            "tef" => Some(("Transferência", true)),
            "ted" => Some(("TED", true)),
            "doc" => Some(("DOC", false)),
            "transferência" | "transferencia" => Some(("Transferência", true)),
            _ => None,
        };
        let Some((nome, feminino)) = so_o_meio else { return titulo };
        match (tx.debito(), feminino) {
            (true, true) => format!("{nome} enviada"),
            (true, false) => format!("{nome} enviado"),
            (false, true) => format!("{nome} recebida"),
            (false, false) => format!("{nome} recebido"),
        }
    }

    /// `sourceFor`: o lançamento como a Dinzo sozinha o teria.
    pub fn origem_de(&self, tx: &Transacao) -> Retrato {
        let multiplicador = if tx.parcelada() { tx.parcelas.unwrap() as f64 } else { 1.0 };
        let valor = self.totais_parcelados.get(&tx.id).copied().unwrap_or_else(|| arredonda2(tx.valor * multiplicador));
        Retrato {
            titulo: self.titulo_de(tx),
            valor: if tx.debito() { -valor } else { valor },
            data: tx.data.clone(),
            categoria: Some(self.categoria_de(tx)),
            carteira: self.carteira_de(tx),
            tags: self.tags_sincronizadas(tx),
            conta: Some(tx.conta.clone()),
            final_cartao: tx.cartao.as_deref().map(|c| c.trim().to_string()),
        }
    }

    /// `descriptionFor`.
    pub fn descricao_de(&self, tx: &Transacao) -> Option<String> {
        let mut partes = Vec::new();
        if tx.parcelada() {
            partes.push(format!("Parcelado em {}x de {}", tx.parcelas.unwrap(), format!("{:.2}", tx.valor).replace('.', ",")));
        }
        if let Some(n) = tx.notas.as_deref().map(str::trim).filter(|n| !n.is_empty()) {
            partes.push(n.to_string());
        }
        let notas = (!partes.is_empty()).then(|| partes.join("\n"));
        notas_com_banco(notas.as_deref(), tx, self.comprador_de(tx).as_deref())
    }

    /// `plan`: [transacoes] cobrem toda a janela [de]..[ate]: um lançamento ligado dentro dela cuja transação
    /// falta sumiu da Dinzo, e fica (a Dinzo às vezes perde transações que o banco mandou).
    pub fn plano(&mut self, transacoes: &[Transacao], ligados: &[Registro], de: NaiveDate, ate: NaiveDate) -> Plano {
        let inicio = self.config.inicio.format("%Y-%m-%d").to_string();
        let (de, ate) = (de.format("%Y-%m-%d").to_string(), ate.format("%Y-%m-%d").to_string());
        let por_id: HashMap<&str, &Registro> = ligados.iter().filter_map(|r| Some((r.dinzo_id.as_deref()?, r))).collect();
        let mut vistas = HashSet::new();
        let mut itens = Vec::new();
        self.achar_pagamentos_de_fatura(transacoes);
        self.achar_reembolsos(transacoes);
        self.achar_totais_parcelados(transacoes);
        let registrados: HashSet<String> = ligados.iter().filter(|r| r.tipo_categoria == Some(INVESTIMENTO)).filter_map(|r| r.dinzo_id.clone()).collect();
        self.achar_aportes(transacoes, &registrados);
        self.achar_movimentos_fora(transacoes);
        for tx in transacoes {
            if tx.projetada || tx.data.as_str() < inicio.as_str() {
                continue;
            }
            vistas.insert(tx.id.clone());
            let existente = por_id.get(tx.id.as_str()).copied();
            if let Some(motivo) = self.motivo_para_pular(tx) {
                itens.push(match existente {
                    Some(r) => Item {
                        transacao: Some(tx.clone()),
                        existente: Some(r.clone()),
                        motivo: Some(motivo),
                        selecionado: !editado_aqui(r),
                        ..Item::novo(Tipo::Apagar)
                    },
                    None => Item {
                        transacao: Some(tx.clone()),
                        motivo: Some(motivo),
                        ..Item::novo(Tipo::Pulada)
                    },
                });
                continue;
            }
            let origem = self.origem_de(tx);
            match existente {
                None => itens.push(Item {
                    transacao: Some(tx.clone()),
                    desejado: Some(origem.clone()),
                    origem: Some(origem),
                    descricao: self.descricao_de(tx),
                    tipo_categoria: Some(self.tipo_de_categoria(tx)),
                    ..Item::novo(Tipo::Criar)
                }),
                Some(r) => itens.push(self.comparar(tx, origem, r)),
            }
        }
        // Ligados cuja transação sumiu da janela; um já marcado ainda pode casar com uma reemitida.
        let mut sumidos = HashSet::new();
        for r in ligados {
            let Some(id) = &r.dinzo_id else { continue };
            if vistas.contains(id) {
                continue;
            }
            let vinculo = Vinculo::de_texto(r.retrato.as_deref());
            let data = vinculo.as_ref().map(|v| v.origem.data.clone()).unwrap_or_else(|| Retrato::do_registro(r, None, &[]).data);
            if data < de || data > ate {
                continue;
            }
            if vinculo.as_ref().is_some_and(|v| v.sumiu.is_some()) {
                sumidos.insert(r.id);
            }
            itens.push(Item {
                existente: Some(r.clone()),
                selecionado: false,
                ..Item::novo(Tipo::Apagar)
            });
        }
        self.casar_reemitidas(&mut itens);
        for item in itens.iter_mut() {
            if item.tipo == Tipo::Apagar && item.transacao.is_none() && item.existente.as_ref().is_some_and(|r| sumidos.contains(&r.id)) {
                *item = Item {
                    existente: item.existente.take(),
                    ..Item::novo(Tipo::Igual)
                };
            }
        }
        Plano { itens }
    }

    /// `_compare`: campo a campo, em três vias. Mudou na Dinzo, vale o novo; mudou nos dois, conflito.
    fn comparar(&self, tx: &Transacao, origem: Retrato, existente: &Registro) -> Item {
        let vinculo = Vinculo::de_texto(existente.retrato.as_deref());
        let atual = Retrato::do_registro(existente, None, vinculo.as_ref().map(|v| v.aplicado.tags.as_slice()).unwrap_or(&[]));
        let Some(vinculo) = vinculo else {
            return Item {
                transacao: Some(tx.clone()),
                origem: Some(origem),
                desejado: Some(atual),
                existente: Some(existente.clone()),
                tipo_categoria: Some(self.tipo_de_categoria(tx)),
                ..Item::novo(Tipo::Atualizar)
            };
        };
        let (velho, aplicado) = (&vinculo.origem, &vinculo.aplicado);
        if velho.mesmos_campos(&origem) {
            return Item {
                transacao: Some(tx.clone()),
                origem: Some(origem),
                existente: Some(existente.clone()),
                ..Item::novo(Tipo::Igual)
            };
        }
        let mut conflito = false;
        fn escolher<T: Clone>(conflito: &mut bool, velho: &T, novo: &T, aplicado: &T, atual: &T, igual: impl Fn(&T, &T) -> bool) -> T {
            if igual(velho, novo) {
                return atual.clone();
            }
            if !igual(aplicado, atual) && !igual(atual, novo) {
                *conflito = true;
            }
            novo.clone()
        }
        let nova_categoria = origem.categoria.clone().or(velho.categoria.clone());
        let desejado = Retrato {
            titulo: escolher(&mut conflito, &velho.titulo, &origem.titulo, &aplicado.titulo, &atual.titulo, |a, b| a == b),
            valor: escolher(&mut conflito, &velho.valor, &origem.valor, &aplicado.valor, &atual.valor, |a: &f64, b: &f64| (a - b).abs() < 0.005),
            data: escolher(&mut conflito, &velho.data, &origem.data, &aplicado.data, &atual.data, |a, b| a == b),
            categoria: escolher(&mut conflito, &velho.categoria, &nova_categoria, &aplicado.categoria, &atual.categoria, |a, b| a == b),
            carteira: escolher(&mut conflito, &velho.carteira, &origem.carteira, &aplicado.carteira, &atual.carteira, |a, b| a == b),
            tags: escolher(&mut conflito, &velho.tags, &origem.tags, &aplicado.tags, &atual.tags, |a: &Vec<String>, b: &Vec<String>| mesmas_tags(a, b)),
            conta: origem.conta.clone(),
            final_cartao: None,
        };
        Item {
            tipo: if conflito { Tipo::Conflito } else { Tipo::Atualizar },
            transacao: Some(tx.clone()),
            origem: Some(origem),
            desejado: Some(desejado),
            existente: Some(existente.clone()),
            tipo_categoria: Some(self.tipo_de_categoria(tx)),
            motivo: None,
            descricao: None,
            selecionado: !conflito,
        }
    }

    /// `_pairReissuedTransactions`: uma compra pendente que voltou com outro id vira uma atualização, não apagar
    /// e criar.
    fn casar_reemitidas(&self, itens: &mut Vec<Item>) {
        let remocoes: Vec<usize> = (0..itens.len()).filter(|&i| itens[i].tipo == Tipo::Apagar && itens[i].transacao.is_none()).collect();
        let mut criacoes: Vec<usize> = (0..itens.len()).filter(|&i| itens[i].tipo == Tipo::Criar).collect();
        let mut tirar = Vec::new();
        for r in remocoes {
            let Some(velho) = Vinculo::de_texto(itens[r].existente.as_ref().unwrap().retrato.as_deref()).map(|v| v.origem) else { continue };
            let Some(conta) = &velho.conta else { continue };
            let achada = criacoes.iter().position(|&c| {
                let s = itens[c].origem.as_ref().unwrap();
                s.conta.as_ref() == Some(conta)
                    && s.valor.signum() == velho.valor.signum()
                    && (s.valor - velho.valor).abs() <= velho.valor.abs() * 0.02 + 0.01
                    && dias(&velho.data, &s.data).abs() <= 7
            });
            let Some(p) = achada else { continue };
            let c = criacoes.remove(p);
            let (tx, origem, existente) = (itens[c].transacao.clone().unwrap(), itens[c].origem.clone().unwrap(), itens[r].existente.clone().unwrap());
            itens[c] = self.comparar(&tx, origem, &existente);
            tirar.push(r);
        }
        tirar.sort_unstable_by(|a, b| b.cmp(a));
        for r in tirar {
            itens.remove(r);
        }
    }
}

fn e_investimentos(c: &Categoria) -> bool {
    c.pai.is_none() && c.titulo.to_lowercase() == "investimentos"
}

/// `_c6Method`: o C6 manda o Pix só com o nome do outro lado; a compra no débito vem com o descritor do cartão.
fn meio_no_c6(tx: &Transacao) -> Option<String> {
    let banco = tx.descricao_original.as_deref().unwrap_or(&tx.descricao).trim().to_lowercase();
    if C6_INVESTIMENTO.is_match(&banco) {
        return None;
    }
    if DESCRITOR_DE_CARTAO.is_match(&banco) || C6_TAG.is_match(&banco) {
        return tx.debito().then(|| "Débito".into());
    }
    Some("Pix".into())
}

/// O vínculo marcado como sumido em [dia], quando a transação do lançamento sumiu da Dinzo; nenhum nos outros casos.
pub fn retrato_sumido(item: &Item, dia: &str) -> Option<String> {
    item.sumiu().then(|| Vinculo::sumido(item.existente.as_ref()?.retrato.as_deref(), dia)).flatten()
}

/// `_editedLocally`.
fn editado_aqui(r: &Registro) -> bool {
    let Some(v) = Vinculo::de_texto(r.retrato.as_deref()) else { return false };
    !Retrato::do_registro(r, None, &v.aplicado.tags).mesmos_campos(&v.aplicado)
}
