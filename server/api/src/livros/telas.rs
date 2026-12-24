//! Cada tela de Livros pronta para o app, a partir das respostas cruas do crosspoint (o contrato está no plano
//! `docs/superpowers/plans/2026-12-21-livros-crosspoint.md`).

use std::collections::{BTreeMap, BTreeSet, HashMap};

use chrono::{DateTime, Datelike, Duration, NaiveDate, Utc};
use serde_json::{Value, json};

use super::contas::*;

/// Os dias por página da linha do tempo (`DAYS_PER_PAGE`).
const DIAS_POR_PAGINA: usize = 21;

const ABAS: [(&str, &str, &str); 4] = [
    ("reading", "lendo", "Lendo"),
    ("paused", "pausado", "Pausados"),
    ("finished", "terminado", "Terminados"),
    ("dnf", "abandonado", "Abandonados"),
];

const MESES_LONGOS: [&str; 12] = [
    "janeiro",
    "fevereiro",
    "março",
    "abril",
    "maio",
    "junho",
    "julho",
    "agosto",
    "setembro",
    "outubro",
    "novembro",
    "dezembro",
];

const DIAS_SEMANA: [&str; 7] = ["seg", "ter", "qua", "qui", "sex", "sáb", "dom"];

fn status_pt(s: Option<&str>) -> Value {
    ABAS.iter().find(|(id, _, _)| Some(*id) == s).map(|(_, pt, _)| json!(pt)).unwrap_or(Value::Null)
}

fn agora_unix(hoje: NaiveDate) -> i64 {
    // Meio-dia de hoje em São Paulo: o bastante para "há quanto" na escala de dias.
    hoje.and_hms_opt(15, 0, 0).map(|t| t.and_utc().timestamp()).unwrap_or(0)
}

/// Um `LivroResumo` do contrato.
fn resumo_livro(l: &Livro, agora: i64) -> Value {
    json!({
        "doc": l.document,
        "titulo": l.nome(),
        "autor": l.author.clone().unwrap_or_default(),
        "percentual": l.percentage,
        "status": status_pt(l.status.as_deref()),
        "sincronizado_em": l.timestamp,
        "sincronizado_texto": l.timestamp.map(|t| ha_quanto(t, agora)),
        "so_historico": l.history_only,
        "tem_capa": tem_capa(l),
    })
}

fn tem_capa(l: &Livro) -> bool {
    l.cover_url.as_deref().is_some_and(|u| !u.is_empty())
}

fn bloco(rotulo: &str, valor: impl ToString) -> Value {
    json!({"rotulo": rotulo, "valor": valor.to_string()})
}

fn dias_texto(n: i64) -> String {
    format!("{n} {}", if n == 1 { "dia" } else { "dias" })
}

fn paginas_texto(n: i64) -> String {
    format!("{n} {}", if n == 1 { "página" } else { "páginas" })
}

/// Os livros lendo, o lido por último primeiro.
fn lendo(livros: &[Livro]) -> Vec<&Livro> {
    let mut v: Vec<&Livro> = livros.iter().filter(|l| l.status.as_deref() == Some("reading")).collect();
    v.sort_by_key(|l| std::cmp::Reverse(l.timestamp.unwrap_or(0)));
    v
}

/// Os livros da atividade que a biblioteca lista.
fn da_biblioteca<'a>(atividade: &'a Atividade, livros: &[Livro]) -> Vec<&'a AtividadeLivro> {
    let docs: BTreeSet<&str> = livros.iter().map(|l| l.document.as_str()).collect();
    atividade.books.iter().filter(|b| docs.contains(b.document.as_str())).collect()
}

fn terminados_no_ano(atividade: &[&AtividadeLivro], ano: i32) -> i64 {
    atividade.iter().filter(|b| b.finished_at.is_some_and(|t| dia_de(t).year() == ano)).count() as i64
}

fn paginas_lidas(atividade: &[&AtividadeLivro]) -> i64 {
    atividade.iter().map(|b| b.pages_read.unwrap_or(0.0)).sum::<f64>().round() as i64
}

/// As páginas lidas em [dia_], de todos os livros.
fn paginas_do_dia(atividade: &Atividade, dia_: NaiveDate) -> f64 {
    let chave_ = chave(dia_);
    atividade.days.iter().filter(|d| d.day == chave_).map(|d| d.pages).sum()
}

/// As páginas que faltam de um livro e, no ritmo dele, quantos dias: as páginas lidas nele nos últimos 14 dias (ou
/// desde o primeiro dia lido, se foi depois) divididas pelos dias corridos, os sem leitura também. O tempo não
/// entra: livro aberto parado não é leitura. Sem total de páginas, ou terminado, nada.
fn faltam(total: Option<i64>, pct: Option<f64>, dias: &[(NaiveDate, f64)], hoje: NaiveDate) -> Option<(i64, Option<i64>)> {
    let total = total.filter(|t| *t > 0)? as f64;
    let resta = (total * (1.0 - pct?.clamp(0.0, 1.0))).round() as i64;
    if resta <= 0 {
        return None;
    }
    let lidos: Vec<&(NaiveDate, f64)> = dias.iter().filter(|(d, p)| *p > 0.0 && *d <= hoje).collect();
    let Some(primeiro) = lidos.iter().map(|(d, _)| *d).min() else { return Some((resta, None)) };
    let inicio = primeiro.max(hoje - Duration::days(13));
    let paginas: f64 = lidos.iter().filter(|(d, _)| *d >= inicio).map(|(_, p)| p).sum();
    let ritmo = paginas / ((hoje - inicio).num_days() + 1) as f64;
    let dias = (ritmo > 0.0).then(|| (resta as f64 / ritmo).ceil() as i64).filter(|d| *d <= 365);
    Some((resta, dias))
}

/// "240 páginas · ~7 dias".
fn faltam_texto((resta, dias): (i64, Option<i64>)) -> String {
    match dias {
        Some(d) => format!("{} · ~{}", paginas_texto(resta), dias_texto(d)),
        None => paginas_texto(resta),
    }
}

/// "🔥 6 dias · 22 páginas hoje · 4 em 2026", a linha do card do Início; as partes zeradas saem.
fn linha_do_inicio(sequencia: i64, paginas_hoje: f64, terminados: i64, ano: i32) -> String {
    let paginas = paginas_hoje.round() as i64;
    let mut partes = vec![format!("🔥 {}", dias_texto(sequencia))];
    if paginas > 0 {
        partes.push(format!("{} hoje", paginas_texto(paginas)));
    }
    if terminados > 0 {
        partes.push(format!("{terminados} em {ano}"));
    }
    partes.join(" · ")
}

/// O que falta de [l], com as páginas de cada dia dele na [atividade] de todos os livros.
fn faltam_do_livro(l: &Livro, atividade: &Atividade, hoje: NaiveDate) -> Option<(i64, Option<i64>)> {
    let ativ = atividade.books.iter().find(|b| b.document == l.document);
    if ativ.is_some_and(|a| a.completed || a.finished_at.is_some()) {
        return None;
    }
    let dias: Vec<(NaiveDate, f64)> = atividade
        .days
        .iter()
        .filter_map(|d| Some((dia(&d.day)?, d.books.iter().filter(|b| b.document == l.document).map(|b| b.pages).sum())))
        .collect();
    faltam(ativ.and_then(|a| a.page_count).or(l.page_count), l.percentage, &dias, hoje)
}

/// O card do Início: o livro lendo, com quantas páginas e dias faltam (`faltam`), e a linha de números.
pub fn inicio(progress: &Value, resumo: &Value, atividade: &Value, hoje: NaiveDate) -> Value {
    let (livros, resumo, atividade) = (livros(progress), de::<Resumo>(resumo), de::<Atividade>(atividade));
    let (atual, _) = sequencias(&dias_lidos(&resumo, &atividade, hoje), hoje);
    let terminados = terminados_no_ano(&da_biblioteca(&atividade, &livros), hoje.year());
    let livro = lendo(&livros).first().copied();
    json!({
        "livro": livro.map(|l| resumo_livro(l, agora_unix(hoje))),
        "faltam": livro.and_then(|l| faltam_do_livro(l, &atividade, hoje)).map(|f| format!("faltam {}", faltam_texto(f))),
        "linha": linha_do_inicio(atual as i64, paginas_do_dia(&atividade, hoje), terminados, hoje.year()),
        "sequencia": atual,
        "hoje_paginas": paginas_do_dia(&atividade, hoje).round() as i64,
        "terminados_ano": terminados,
        "ano": hoje.year(),
    })
}

/// A Biblioteca: saudação, os três números do topo e as quatro abas ordenadas como `sortForTab`.
pub fn biblioteca(progress: &Value, resumo: &Value, atividade: &Value, agora: DateTime<Utc>) -> Value {
    let (livros, resumo, atividade) = (livros(progress), de::<Resumo>(resumo), de::<Atividade>(atividade));
    let hoje = hoje_sp(agora);
    let unix = agora.timestamp();
    let terminou: HashMap<&str, i64> = atividade.books.iter().filter_map(|b| Some((b.document.as_str(), b.finished_at?))).collect();
    let abas: Vec<Value> = ABAS
        .iter()
        .map(|(id, pt, nome)| {
            let mut v: Vec<&Livro> = livros.iter().filter(|l| l.status.as_deref() == Some(*id)).collect();
            let chave = |l: &Livro| match *id {
                "finished" => terminou.get(l.document.as_str()).copied().or(l.status_at).or(l.timestamp).unwrap_or(0),
                "reading" => l.timestamp.unwrap_or(0),
                _ => l.status_at.or(l.timestamp).unwrap_or(0),
            };
            v.sort_by_key(|l| std::cmp::Reverse(chave(l)));
            json!({"id": pt, "nome": nome, "total": v.len(), "livros": v.iter().map(|l| resumo_livro(l, unix)).collect::<Vec<_>>()})
        })
        .collect();
    let total = |id: &str| livros.iter().filter(|l| l.status.as_deref() == Some(id)).count();
    let numero = |valor: String, rotulo: &str| json!({"valor": valor, "rotulo": rotulo});
    let (atual, _) = sequencias(&dias_lidos(&resumo, &atividade, hoje), hoje);
    let resumo_topo = vec![
        numero(atual.to_string(), "dias seguidos"),
        numero(milhar(paginas_lidas(&da_biblioteca(&atividade, &livros))), "páginas lidas"),
        numero(total("finished").to_string(), "terminados"),
    ];
    json!({"saudacao": saudacao(hora_sp(agora)), "resumo": resumo_topo, "abas": abas, "vazia": livros.is_empty()})
}

fn grifo(g: &GrifoCru, hoje: NaiveDate) -> Value {
    let legenda = [g.chapter.clone().filter(|c| !c.is_empty()), g.created_at.map(|t| data_curta(dia_de(t), hoje))]
        .into_iter()
        .flatten()
        .collect::<Vec<_>>()
        .join(" · ");
    json!({
        "id": g.id,
        "doc": g.document,
        "texto": g.text,
        "nota": g.note,
        "capitulo": g.chapter,
        "criado_em": g.created_at,
        "legenda": legenda,
    })
}

/// Os grifos de todos os livros da biblioteca, agrupados por livro na ordem do grifo mais novo, e o do dia.
pub fn grifos(progress: &Value, clippings: &Value, hoje: NaiveDate) -> Value {
    let livros = livros(progress);
    let por_doc: HashMap<&str, &Livro> = livros.iter().map(|l| (l.document.as_str(), l)).collect();
    let mut todos: Vec<GrifoCru> = de::<Vec<GrifoCru>>(&clippings["items"]);
    todos.retain(|g| por_doc.contains_key(g.document.as_str()));
    todos.sort_by_key(|g| std::cmp::Reverse(g.created_at.unwrap_or(0)));
    let mut ordem: Vec<&str> = Vec::new();
    let mut grupos: HashMap<&str, Vec<Value>> = HashMap::new();
    for g in &todos {
        if !grupos.contains_key(g.document.as_str()) {
            ordem.push(&g.document);
        }
        grupos.entry(&g.document).or_default().push(grifo(g, hoje));
    }
    let agora = agora_unix(hoje);
    json!({
        "do_dia": (!todos.is_empty()).then(|| {
            let g = &todos[indice_do_dia(todos.len(), hoje)];
            let mut v = grifo(g, hoje);
            v["livro"] = resumo_livro(por_doc[g.document.as_str()], agora);
            v
        }),
        "livros": ordem.iter().map(|d| json!({"livro": resumo_livro(por_doc[d], agora), "grifos": grupos[d]})).collect::<Vec<_>>(),
    })
}

/// O que aconteceu com um livro num dia, em palavras (`dayEvent`), em páginas; o tempo que o Kindle e o X3
/// mediram ([segundos], de `stats/activity/books`) só diz que um dia sem a porcentagem andar foi leitura, não "abriu".
fn evento(entrada: &DiaLivro, ativ: Option<&AtividadeLivro>, dia_: NaiveDate, segundos: f64) -> (String, Option<String>, bool) {
    let em = |t: Option<i64>| t.is_some_and(|t| dia_de(t) == dia_);
    let terminou = em(ativ.and_then(|a| a.finished_at));
    let comecou = entrada.started || (em(ativ.and_then(|a| a.started_at)) && entrada.from <= 0.02);
    let andou = pct(entrada.from) != pct(entrada.to);
    let trecho = if andou { format!("{} a {}", pct(entrada.from), pct(entrada.to)) } else { format!("em {}", pct(entrada.to)) };
    let leu_tempo = segundos >= 30.0;
    let leu = if entrada.pages > 0.0 {
        format!("Leu {} · {trecho}", paginas_texto(entrada.pages.round() as i64))
    } else if andou || leu_tempo {
        format!("Leu {trecho}")
    } else {
        format!("Abriu {trecho}")
    };
    if comecou || terminou {
        let texto = [comecou.then_some("Começou a ler"), terminou.then_some("Terminou")]
            .into_iter()
            .flatten()
            .collect::<Vec<_>>()
            .join(" · ");
        let detalhe = (entrada.pages > 0.0 || andou || leu_tempo).then_some(leu);
        return (texto, detalhe, terminou);
    }
    (leu, None, false)
}

/// "seg, 21 dez", com o ano quando não é o de [hoje].
fn rotulo_dia(d: NaiveDate, hoje: NaiveDate) -> String {
    format!("{}, {}", DIAS_SEMANA[d.weekday().num_days_from_monday() as usize], data_curta(d, hoje))
}

/// A linha do tempo (`Timeline`): os dias com leitura, do mais novo, 21 por página.
/// Os livros da biblioteca que aparecem na atividade, para pedir os segundos de cada dia a `stats/activity/books`.
pub fn docs_da_atividade(progress: &Value, atividade: &Value) -> Vec<String> {
    let docs: BTreeSet<String> = livros(progress).into_iter().map(|l| l.document).collect();
    let lidos: BTreeSet<String> = de::<Atividade>(atividade)
        .days
        .into_iter()
        .flat_map(|d| d.books)
        .map(|b| b.document)
        .filter(|d| docs.contains(d))
        .collect();
    lidos.into_iter().collect()
}

pub fn linha_do_tempo(progress: &Value, atividade: &Value, por_livro: &Value, pagina: usize, hoje: NaiveDate) -> Value {
    let (livros, atividade, por_livro) = (livros(progress), de::<Atividade>(atividade), de::<PorLivro>(por_livro));
    let segundos: HashMap<(&str, &str), f64> = por_livro
        .books
        .iter()
        .flat_map(|b| b.days.iter().map(move |d| ((b.document.as_str(), d.day.as_str()), d.seconds)))
        .collect();
    let por_doc: HashMap<&str, &Livro> = livros.iter().map(|l| (l.document.as_str(), l)).collect();
    let ativs: HashMap<&str, &AtividadeLivro> = atividade.books.iter().map(|b| (b.document.as_str(), b)).collect();
    // A primeira posição enviada é só a base; uma data de início escolhida é o evento dela.
    let mut primeiro_sync: HashMap<&str, &str> = HashMap::new();
    let mut inicio_escolhido: HashMap<&str, &str> = HashMap::new();
    for d in &atividade.days {
        for b in &d.books {
            if b.syncs > 0 && primeiro_sync.get(b.document.as_str()).is_none_or(|p| d.day.as_str() < *p) {
                primeiro_sync.insert(&b.document, &d.day);
            }
            if b.started {
                inicio_escolhido.insert(&b.document, &d.day);
            }
        }
    }
    let mut dias: Vec<Value> = Vec::new();
    for d in atividade.days.iter().rev() {
        let Some(dia_) = dia(&d.day) else { continue };
        let eventos: Vec<Value> = d
            .books
            .iter()
            .filter(|b| {
                let ativ = ativs.get(b.document.as_str()).copied();
                let terminou = ativ.and_then(|a| a.finished_at);
                let parado = b.pages <= 0.0 && b.to <= b.from;
                let envio_inicial = inicio_escolhido.contains_key(b.document.as_str())
                    && primeiro_sync.get(b.document.as_str()) == Some(&d.day.as_str())
                    && inicio_escolhido.get(b.document.as_str()) != Some(&d.day.as_str())
                    && parado
                    && dia_de(terminou.unwrap_or(0)) != dia_;
                let reabriu = parado && terminou.is_some_and(|t| dia_de(t) < dia_);
                por_doc.contains_key(b.document.as_str()) && !envio_inicial && !reabriu
            })
            .map(|b| {
                let s = segundos.get(&(b.document.as_str(), d.day.as_str())).copied().unwrap_or(0.0);
                let (texto, detalhe, terminado) = evento(b, ativs.get(b.document.as_str()).copied(), dia_, s);
                let l = por_doc[b.document.as_str()];
                json!({"doc": b.document, "titulo": l.nome(), "tem_capa": tem_capa(l), "terminado": terminado, "texto": texto, "detalhe": detalhe})
            })
            .collect();
        if !eventos.is_empty() {
            dias.push(json!({"dia": d.day, "rotulo": rotulo_dia(dia_, hoje), "eventos": eventos}));
        }
    }
    let inicio = pagina * DIAS_POR_PAGINA;
    let agora = agora_unix(hoje);
    json!({
        "lendo": lendo(&livros).iter().map(|l| resumo_livro(l, agora)).collect::<Vec<_>>(),
        "dias": dias.iter().skip(inicio).take(DIAS_POR_PAGINA).cloned().collect::<Vec<_>>(),
        "mais": dias.len() > inicio + DIAS_POR_PAGINA,
    })
}

fn chave(d: NaiveDate) -> String {
    d.format("%Y-%m-%d").to_string()
}

/// As semanas (segundas) de uma escala, [voltar] períodos antes de agora, o primeiro e o último dia e o rótulo
/// (`calendarRange`).
fn periodo(escala: &str, voltar: i64, hoje: NaiveDate) -> (Vec<NaiveDate>, NaiveDate, NaiveDate, String, String) {
    if escala == "mes" {
        let meses = hoje.year() * 12 + hoje.month0() as i32 - voltar as i32;
        let primeiro = NaiveDate::from_ymd_opt(meses.div_euclid(12), meses.rem_euclid(12) as u32 + 1, 1).unwrap();
        let ultimo = primeiro.checked_add_months(chrono::Months::new(1)).unwrap() - Duration::days(1);
        let mut semanas = Vec::new();
        let mut m = segunda_de(primeiro);
        while m <= ultimo {
            semanas.push(m);
            m += Duration::days(7);
        }
        let nome = MESES_LONGOS[primeiro.month0() as usize];
        let mao = if voltar > 0 { format!("Meu {nome}") } else { "Meu mês".into() };
        return (semanas, primeiro, ultimo, format!("{nome} de {}", primeiro.year()), mao);
    }
    let (quantas, mao) = if escala == "trimestre" {
        (13, if voltar > 0 { "Meus 3 meses" } else { "Meus últimos 3 meses" })
    } else {
        (52, if voltar > 0 { "Meu ano" } else { "Meu último ano" })
    };
    let fim = segunda_de(hoje) - Duration::days(voltar * quantas * 7);
    let semanas: Vec<NaiveDate> = (0..quantas).map(|i| fim - Duration::days((quantas - 1 - i) * 7)).collect();
    let (primeiro, ultimo) = (semanas[0], fim + Duration::days(6));
    let ate = ultimo.min(hoje);
    let de_ =
        if primeiro.year() == ate.year() { mes_curto(primeiro.month()).to_string() } else { format!("{} {}", mes_curto(primeiro.month()), primeiro.year()) };
    (semanas, primeiro, ultimo, format!("{de_} a {} {}", mes_curto(ate.month()), ate.year()), mao.into())
}

/// O calendário de dias lidos (`ReadingCalendar`): páginas e tempo medido ficam separados.
fn calendario(livros: &[Livro], resumo: &Resumo, atividade: &Atividade, escala: &str, voltar: i64, hoje: NaiveDate) -> Value {
    // Páginas por dia (`pagesByDay`): qualquer sync marca o dia; datas escolhidas contam 0.
    let mut paginas: BTreeMap<NaiveDate, f64> =
        atividade.days.iter().filter(|d| d.syncs > 0 || d.pages > 0.0).filter_map(|d| Some((dia(&d.day)?, d.pages))).collect();
    for d in atividade.reading_days.iter().filter_map(|d| dia(d)) {
        paginas.entry(d).or_insert(0.0);
    }
    // Tempo por dia (`timeByDay`): histórico dos aparelhos e datas escolhidas, com os segundos quando há.
    let segundos: BTreeMap<NaiveDate, f64> = resumo.daily.iter().filter_map(|d| Some((dia(&d.date)?, d.seconds))).collect();
    let mut tempo: BTreeMap<NaiveDate, Option<f64>> = BTreeMap::new();
    let limite = hoje - Duration::days(730);
    for d in dias_lidos(resumo, atividade, hoje + Duration::days(366)).into_iter().filter(|d| *d > limite) {
        tempo.insert(d, segundos.get(&d).copied());
    }
    for (d, s) in &segundos {
        if *s > 0.0 {
            tempo.entry(*d).or_insert(Some(*s));
        }
    }
    let lidos: BTreeSet<NaiveDate> = paginas.keys().chain(tempo.keys()).copied().collect();
    let tem_paginas = paginas.values().any(|p| *p > 0.0);
    let tem_diario = !resumo.daily.is_empty();
    let por_pagina = Niveis::de(&paginas.iter().map(|(d, p)| (*d, *p)).collect::<Vec<_>>(), 20.0, hoje);
    let por_tempo = Niveis::de(&tempo.iter().filter_map(|(d, s)| Some((*d, (*s)?))).collect::<Vec<_>>(), 30.0 * 60.0, hoje);
    let pag = |d: &NaiveDate| paginas.get(d).copied().unwrap_or(0.0);
    let seg = |d: &NaiveDate| tempo.get(d).copied().flatten();
    let sem_medida = |d: &NaiveDate| tem_diario && lidos.contains(d) && pag(d) <= 0.0 && seg(d).is_none();
    let nivel = |d: &NaiveDate| {
        if !lidos.contains(d) {
            0
        } else if pag(d) > 0.0 {
            por_pagina.nivel(Some(pag(d)))
        } else if let Some(s) = seg(d) {
            por_tempo.nivel(Some(s))
        } else {
            2
        }
    };
    let (semanas, primeiro, ultimo, rotulo, mao) = periodo(escala, voltar, hoje);
    let visivel = |d: &NaiveDate| *d >= primeiro && *d <= ultimo && *d <= hoje;
    let grade: Vec<Vec<Value>> = semanas
        .iter()
        .map(|m| {
            (0..7)
                .map(|r| {
                    let d = *m + Duration::days(r);
                    if !visivel(&d) {
                        return json!({"dia": chave(d), "nivel": -1});
                    }
                    json!({"dia": chave(d), "nivel": nivel(&d), "paginas": pag(&d), "segundos": seg(&d), "sem_medida": sem_medida(&d)})
                })
                .collect()
        })
        .collect();
    let (mut conta, mut total_pag, mut maior, mut corrida) = (0, 0.0, 0, 0);
    let mut d = primeiro;
    let mut docs: Vec<&str> = Vec::new();
    while d <= ultimo && d <= hoje {
        if lidos.contains(&d) {
            conta += 1;
            corrida += 1;
        } else {
            corrida = 0;
        }
        maior = maior.max(corrida);
        total_pag += pag(&d);
        d += Duration::days(1);
    }
    for dia_ in &atividade.days {
        if dia(&dia_.day).is_some_and(|x| x >= primeiro && x <= ultimo) {
            docs.extend(dia_.books.iter().map(|b| b.document.as_str()));
        }
    }
    let mut resumo_ = vec![bloco("dias de leitura", conta)];
    if tem_paginas {
        resumo_.push(bloco("páginas lidas", milhar(total_pag.round() as i64)));
    }
    resumo_.push(bloco("dias seguidos", maior));
    json!({
        "escala": escala,
        "voltar": voltar,
        "rotulo": rotulo,
        "titulo_mao": mao,
        "semanas": grade,
        "resumo": resumo_,
        "humores": humores_de(livros, &docs, 3).into_iter().map(|(h, _)| h).collect::<Vec<_>>(),
        "fonte": if tem_paginas { "páginas" } else { "tempo" },
    })
}

/// Os humores mais comuns dos livros [docs], sem o ritmo e sem os abandonados (`topMoods`).
fn humores_de(livros: &[Livro], docs: &[&str], n: usize) -> Vec<(String, i64)> {
    let docs: BTreeSet<&str> = docs.iter().copied().collect();
    let escolhidos = livros.iter().filter(|l| docs.contains(l.document.as_str()) && l.status.as_deref() != Some("dnf"));
    contar(escolhidos.map(|l| &l.moods)).into_iter().filter(|(h, _)| !e_ritmo(h)).take(n).collect()
}

fn meta_do_ano(metas: &Value, ano: i32) -> Value {
    de::<Metas>(metas)
        .goals
        .into_iter()
        .find(|g| g.year == ano)
        .map(|g| json!({"ano": g.year, "alvo": g.target, "feitos": g.completed}))
        .unwrap_or(Value::Null)
}

/// A Visão geral das Estatísticas: o resumo geral (cada número diz o período quando não é desde sempre), os
/// terminados, os gostos, o calendário e as barras do tempo. O dia vem à parte (`dia`).
pub fn estatisticas(progress: &Value, resumo: &Value, atividade: &Value, escala: &str, voltar: i64, hoje: NaiveDate) -> Value {
    let (livros, resumo, atividade) = (livros(progress), de::<Resumo>(resumo), de::<Atividade>(atividade));
    let titulos: HashMap<&str, String> = livros.iter().map(|l| (l.document.as_str(), l.nome())).collect();
    let mostrados = da_biblioteca(&atividade, &livros);
    let mut terminados: Vec<&&AtividadeLivro> = mostrados.iter().filter(|b| b.completed || b.finished_at.is_some()).collect();
    terminados.sort_by_key(|b| std::cmp::Reverse(b.finished_at.unwrap_or(0)));
    let duracoes: Vec<i64> = terminados.iter().filter_map(|b| b.days_to_finish).filter(|d| *d > 0).collect();
    let media_dias =
        if duracoes.is_empty() { "-".to_string() } else { dias_texto((duracoes.iter().sum::<i64>() as f64 / duracoes.len() as f64).round() as i64) };
    let tem_tempo = resumo.tem_tempo();
    let (atual, maior) = sequencias(&dias_lidos(&resumo, &atividade, hoje), hoje);
    let semana: f64 = (0..7).map(|i| paginas_do_dia(&atividade, hoje - Duration::days(i))).sum();
    // Em páginas; o tempo, inflado por livro aberto parado, só no fim.
    let mut geral = vec![
        bloco("Páginas lidas", milhar(paginas_lidas(&mostrados))),
        bloco("Páginas por dia (7 dias)", milhar((semana / 7.0).round() as i64)),
        bloco("Livros terminados", terminados.len()),
        bloco(&format!("Terminados em {}", hoje.year()), terminados_no_ano(&mostrados, hoje.year())),
        bloco("Lendo agora", lendo(&livros).len()),
        bloco("Média para terminar", media_dias),
        bloco("Sequência atual", dias_texto(atual as i64)),
        bloco("Maior sequência", dias_texto(maior.max(resumo.streak.max(0) as u32) as i64)),
    ];
    if tem_tempo {
        geral.push(bloco("Tempo lido", duracao(resumo.seconds)));
    }
    // O que você leu (`WhatYouRead`): sem os abandonados.
    let lidos: Vec<&Livro> = livros.iter().filter(|l| l.status.as_deref() != Some("dnf")).collect();
    let todos_humores = contar(lidos.iter().map(|l| &l.moods));
    let humores: Vec<Value> = todos_humores
        .iter()
        .filter(|(h, _)| !e_ritmo(h))
        .take(5)
        .map(|(h, n)| json!({"nome": h, "emoji": emoji_humor(h), "total": n}))
        .collect();
    let ritmo = todos_humores.iter().find(|(h, _)| e_ritmo(h)).map(|(h, _)| json!({"nome": h, "emoji": emoji_humor(h)}));
    let generos: Vec<Value> = contar(lidos.iter().map(|l| &l.genres)).into_iter().take(5).map(|(g, n)| json!({"nome": g, "total": n})).collect();
    // Quando lê, só com tempo medido (`hasReadingTime`): o sync não tem páginas por hora.
    let (hora, semana, aparelhos) = if tem_tempo {
        let barras = |rotulos: &[&str], valores: &[f64]| -> Value {
            rotulos
                .iter()
                .enumerate()
                .map(|(i, r)| {
                    let s = valores.get(i).copied().unwrap_or(0.0);
                    json!({"rotulo": r, "segundos": s, "texto": duracao(s)})
                })
                .collect()
        };
        let nomes: Vec<String> = resumo.devices.iter().filter_map(|d| d.device.clone()).collect();
        (barras(&["Manhã", "Tarde", "Noite", "Madrugada"], &resumo.tod), barras(&["Seg", "Ter", "Qua", "Qui", "Sex", "Sáb", "Dom"], &resumo.dow), nomes)
    } else {
        (Value::Null, Value::Null, Vec::new())
    };
    json!({
        "resumo": geral,
        "terminados": terminados.iter().map(|b| json!({
            "doc": b.document,
            "titulo": titulos.get(b.document.as_str()).cloned().unwrap_or_else(|| b.document.clone()),
            "data": b.finished_at.map(|t| data_longa(dia_de(t))).unwrap_or_else(|| "Data desconhecida".into()),
        })).collect::<Vec<_>>(),
        "humores": humores,
        "ritmo": ritmo,
        "generos": generos,
        "calendario": calendario(&livros, &resumo, &atividade, escala, voltar, hoje),
        "hora_do_dia": hora,
        "dia_da_semana": semana,
        "aparelhos": aparelhos,
    })
}

/// As sessões com o hash de cada livro como a biblioteca o conhece: uma sessão gravada com o hash de uma cópia
/// juntada (`aliases`) passa para o livro.
fn com_canonicos(livros: &[Livro], sessoes: &[Sessao]) -> Vec<Sessao> {
    let canonico: HashMap<&str, &str> = livros.iter().flat_map(|l| l.aliases.iter().map(move |a| (a.as_str(), l.document.as_str()))).collect();
    sessoes
        .iter()
        .map(|s| Sessao {
            doc: canonico.get(s.doc.as_str()).map_or_else(|| s.doc.clone(), |c| c.to_string()),
            ..s.clone()
        })
        .collect()
}

/// As sessões de [dia_], no dia local de cada uma.
fn sessoes_em(sessoes: &[Sessao], dia_: NaiveDate) -> impl Iterator<Item = &Sessao> {
    sessoes.iter().filter(move |s| s.inicio_local().is_some_and(|t| t.date() == dia_))
}

/// Os livros que podem ter lido em [dia_]: os da atividade do dia e os das sessões, para pedir os segundos de
/// cada um a `stats/activity/books`.
pub fn docs_do_dia(progress: &Value, atividade: &Value, sessoes: &[Sessao], dia_: NaiveDate) -> Vec<String> {
    let atividade = de::<Atividade>(atividade);
    let sessoes = com_canonicos(&livros(progress), sessoes);
    let chave_ = chave(dia_);
    let mut docs: BTreeSet<String> = atividade.days.iter().filter(|d| d.day == chave_).flat_map(|d| d.books.iter().map(|b| b.document.clone())).collect();
    docs.extend(sessoes_em(&sessoes, dia_).map(|s| s.doc.clone()));
    docs.into_iter().collect()
}

/// O resumo de um dia, o cartão do topo das Estatísticas: as páginas e cada livro com as dele e o trecho (quando a
/// porcentagem mudou). O tempo não aparece: só traz para a lista o livro lido sem página contada, como as sessões
/// medidas (X3) sem sync no dia.
pub fn resumo_do_dia(progress: &Value, resumo: &Value, atividade: &Value, por_livro: &Value, sessoes: &[Sessao], dia_: NaiveDate, hoje: NaiveDate) -> Value {
    let (livros, resumo, atividade, por_livro) = (livros(progress), de::<Resumo>(resumo), de::<Atividade>(atividade), de::<PorLivro>(por_livro));
    let titulos: HashMap<&str, String> = livros.iter().map(|l| (l.document.as_str(), l.nome())).collect();
    let capas: HashMap<&str, bool> = livros.iter().map(|l| (l.document.as_str(), tem_capa(l))).collect();
    let sessoes = &com_canonicos(&livros, sessoes)[..];
    let chave_ = chave(dia_);
    let tem_tempo = resumo.tem_tempo();
    let entradas: Vec<&DiaLivro> = atividade.days.iter().filter(|d| d.day == chave_).flat_map(|d| d.books.iter()).collect();
    let segundos_de = |doc: &str| -> f64 {
        por_livro
            .books
            .iter()
            .filter(|b| b.document == doc)
            .flat_map(|b| b.days.iter())
            .filter(|d| d.day == chave_)
            .map(|d| d.seconds)
            .sum()
    };
    let do_dia: Vec<&Sessao> = sessoes_em(sessoes, dia_).collect();
    let mut docs: Vec<&str> = Vec::new();
    for d in entradas.iter().map(|e| e.document.as_str()).chain(do_dia.iter().map(|s| s.doc.as_str())) {
        if !docs.contains(&d) {
            docs.push(d);
        }
    }
    let mut lista: Vec<(f64, f64, Value)> = docs
        .into_iter()
        .filter_map(|doc| {
            let titulo = titulos.get(doc)?;
            let segundos = if tem_tempo { segundos_de(doc) } else { 0.0 };
            let entrada = entradas.iter().find(|e| e.document == doc);
            let paginas = entrada.map(|e| e.pages).unwrap_or(0.0);
            let andou = entrada.is_some_and(|e| e.to > e.from);
            let com_sessao = do_dia.iter().any(|s| s.doc == doc);
            if paginas <= 0.0 && !andou && segundos <= 0.0 && !com_sessao {
                return None;
            }
            let v = json!({
                "doc": doc,
                "titulo": titulo,
                "tem_capa": capas.get(doc).copied().unwrap_or(false),
                "paginas": paginas.round() as i64,
                "trecho": entrada.filter(|e| pct(e.from) != pct(e.to)).map(|e| format!("{} a {}", pct(e.from), pct(e.to))),
            });
            Some((segundos, paginas, v))
        })
        .collect();
    lista.sort_by(|a, b| b.1.total_cmp(&a.1).then(b.0.total_cmp(&a.0)));
    // Para trás, até o primeiro dia com qualquer leitura.
    let primeiro = dias_lidos(&resumo, &atividade, hoje)
        .into_iter()
        .chain(resumo.daily.iter().filter(|d| d.seconds > 0.0).filter_map(|d| dia(&d.date)))
        .chain(sessoes.iter().filter_map(|s| s.inicio_local().map(|t| t.date())))
        .min();
    let ontem = dia_ - Duration::days(1);
    let paginas: f64 = entradas.iter().map(|e| e.pages).sum();
    json!({
        "dia": chave_,
        "rotulo": if dia_ == hoje { "Hoje".to_string() } else if dia_ == hoje - Duration::days(1) { "Ontem".to_string() } else { rotulo_dia(dia_, hoje) },
        "data": rotulo_dia(dia_, hoje),
        "hoje": dia_ == hoje,
        "anterior": primeiro.filter(|p| ontem >= *p).map(|_| chave(ontem)),
        "seguinte": (dia_ < hoje).then(|| chave(dia_ + Duration::days(1))),
        "paginas": paginas.round() as i64,
        "livros": lista.into_iter().map(|(_, _, v)| v).collect::<Vec<_>>(),
    })
}

/// A data de um instante unix, ou nada.
fn data(t: Option<i64>) -> Option<String> {
    t.filter(|t| *t > 0).map(|t| data_longa(dia_de(t)))
}

/// A data de calendário que o aparelho manda como meia-noite UTC.
fn data_utc(t: Option<i64>) -> Option<String> {
    t.filter(|t| *t > 0).and_then(|t| DateTime::from_timestamp(t, 0)).map(|t| data_longa(t.date_naive()))
}

/// O período do card de compartilhar (`sharePeriod`): começo, fim, até onde conta, nome, rótulo do gráfico e as
/// fatias do gráfico (a chave de cada uma e se é a atual). `voltar` 0 é o período até hoje.
fn periodo_compartilhar(periodo: &str, voltar: i64, hoje: NaiveDate) -> (NaiveDate, NaiveDate, NaiveDate, String, &'static str, Vec<(String, bool)>) {
    let (inicio, fim) = match periodo {
        "semana" => {
            let s = segunda_de(hoje) - Duration::days(7 * voltar);
            (s, s + Duration::days(6))
        }
        "mes" => {
            let meses = hoje.year() * 12 + hoje.month0() as i32 - voltar as i32;
            let p = NaiveDate::from_ymd_opt(meses.div_euclid(12), meses.rem_euclid(12) as u32 + 1, 1).unwrap();
            (p, p.checked_add_months(chrono::Months::new(1)).unwrap() - Duration::days(1))
        }
        _ => {
            let ano = hoje.year() - voltar as i32;
            (NaiveDate::from_ymd_opt(ano, 1, 1).unwrap(), NaiveDate::from_ymd_opt(ano, 12, 31).unwrap())
        }
    };
    let ate = if voltar > 0 { fim } else { hoje };
    let outro_ano = inicio.year() != hoje.year();
    let nome = match periodo {
        "semana" => match voltar {
            0 => "Esta semana".to_string(),
            1 => "Semana passada".to_string(),
            _ => format!(
                "Semana de {}",
                if outro_ano {
                    format!("{} {} {}", inicio.day(), mes_curto(inicio.month()), inicio.year())
                } else {
                    format!("{} {}", inicio.day(), mes_curto(inicio.month()))
                }
            ),
        },
        "mes" => {
            let n = MESES_LONGOS[inicio.month0() as usize];
            if outro_ano { format!("{n} de {}", inicio.year()) } else { n.to_string() }
        }
        _ => inicio.year().to_string(),
    };
    let fatias = if periodo == "ano" {
        let atual = format!("{}-{:02}", hoje.year(), hoje.month());
        (1..=12).map(|m| format!("{}-{m:02}", inicio.year())).map(|k| (k.clone(), voltar == 0 && k == atual)).collect()
    } else {
        let dias = (fim - inicio).num_days() + 1;
        (0..dias).map(|i| inicio + Duration::days(i)).map(|d| (chave(d), voltar == 0 && d == hoje)).collect()
    };
    (inicio, fim, ate, nome, if periodo == "ano" { "PÁGINAS POR MÊS" } else { "PÁGINAS POR DIA" }, fatias)
}

/// O card de compartilhar as estatísticas (`StatsShare`): números, capas, humores e o gráfico de páginas.
pub fn compartilhar(progress: &Value, resumo: &Value, atividade: &Value, periodo: &str, voltar: i64, hoje: NaiveDate) -> Value {
    let (livros, resumo, atividade) = (livros(progress), de::<Resumo>(resumo), de::<Atividade>(atividade));
    let (inicio, _, ate, nome, rotulo, fatias) = periodo_compartilhar(periodo, voltar, hoje);
    let (de_, ate_) = (chave(inicio), chave(ate));
    let no_periodo = |dia: &str| dia >= de_.as_str() && dia <= ate_.as_str();
    let na_biblioteca: BTreeSet<&str> = livros.iter().map(|l| l.document.as_str()).collect();
    let mut terminados: Vec<&AtividadeLivro> = atividade
        .books
        .iter()
        .filter(|b| na_biblioteca.contains(b.document.as_str()) && b.finished_at.is_some_and(|t| no_periodo(&chave(dia_de(t)))))
        .collect();
    terminados.sort_by_key(|b| std::cmp::Reverse(b.finished_at.unwrap_or(0)));
    let dias: Vec<&Dia> = atividade.days.iter().filter(|d| no_periodo(&d.day)).collect();
    let paginas = dias.iter().map(|d| d.pages).sum::<f64>().round() as i64;
    let mut lidos: Vec<&str> = Vec::new();
    for d in dias.iter().rev() {
        for b in &d.books {
            if na_biblioteca.contains(b.document.as_str()) && !lidos.contains(&b.document.as_str()) {
                lidos.push(&b.document);
            }
        }
    }
    let com_paginas: Vec<&str> = dias.iter().filter(|d| d.pages > 0.0).map(|d| d.day.as_str()).collect();
    let rotulo_terminados = match (periodo, voltar) {
        ("semana", 0) => "terminados nesta semana".to_string(),
        ("semana", 1) => "terminados na semana passada".to_string(),
        ("semana", _) => "terminados naquela semana".to_string(),
        _ => format!("terminados em {nome}"),
    };
    let mut numeros = vec![bloco(&rotulo_terminados, terminados.len()), bloco("páginas lidas", milhar(paginas))];
    numeros.push(bloco("dias lidos", com_paginas.len()));
    if voltar > 0 {
        let datas: BTreeSet<NaiveDate> = com_paginas.iter().filter_map(|d| dia(d)).collect();
        let mut maior = 0;
        let mut seguidos = 0;
        let mut antes: Option<NaiveDate> = None;
        for d in &datas {
            seguidos = if antes.is_some_and(|a| *d - a == Duration::days(1)) { seguidos + 1 } else { 1 };
            maior = maior.max(seguidos);
            antes = Some(*d);
        }
        numeros.push(bloco("maior sequência", maior));
    } else {
        numeros.push(bloco("dias seguidos", sequencias(&dias_lidos(&resumo, &atividade, hoje), hoje).0));
    }
    let mut capas: Vec<&str> = terminados.iter().map(|b| b.document.as_str()).collect();
    for d in &lidos {
        if !capas.contains(d) {
            capas.push(d);
        }
    }
    let docs_humor: Vec<&str> = if terminados.is_empty() { lidos.clone() } else { terminados.iter().map(|b| b.document.as_str()).collect() };
    let mut por_fatia: HashMap<String, f64> = HashMap::new();
    for d in &dias {
        let k = if periodo == "ano" { d.day.chars().take(7).collect() } else { d.day.clone() };
        *por_fatia.entry(k).or_default() += d.pages;
    }
    let barras: Vec<Value> = fatias
        .iter()
        .map(|(k, atual)| json!({"paginas": por_fatia.get(k).copied().unwrap_or(0.0).round() as i64, "atual": atual}))
        .collect();
    let primeiro = atividade.days.iter().map(|d| d.day.clone()).min().unwrap_or_else(|| chave(hoje));
    let (_, _, ate_antes, ..) = periodo_compartilhar(periodo, voltar + 1, hoje);
    let titulo = format!("{} em livros", maiuscula(&nome));
    let meu = match (periodo, voltar) {
        ("semana", 0) => "Minha semana em livros".to_string(),
        ("semana", _) => format!("Minha {} em livros", nome.to_lowercase()),
        _ => format!("Meu {nome} em livros"),
    };
    let t = terminados.len();
    json!({
        "titulo": titulo,
        "nome": maiuscula(&nome),
        "numeros": numeros,
        "capas": capas.into_iter().take(12).collect::<Vec<_>>(),
        "humores": humores_de(&livros, &docs_humor, 3).into_iter().map(|(h, _)| h).collect::<Vec<_>>(),
        "grafico": {"rotulo": rotulo, "barras": barras},
        "texto": format!("{meu}: {t} {}, {} páginas lidas. Registrado com o CrossPoint Sync.", if t == 1 { "terminado" } else { "terminados" }, milhar(paginas)),
        "pode_voltar": chave(ate_antes) >= primeiro,
    })
}

fn maiuscula(s: &str) -> String {
    let mut c = s.chars();
    c.next().map(|p| p.to_uppercase().chain(c).collect()).unwrap_or_default()
}

/// A tela de um livro. O tempo é o da atividade de cada dia, que soma o Kindle e o X3 (o mesmo do calendário e
/// do cartão do dia): a ficha do crosspoint (`stats/books/:doc`, em [stats]) só tem o histórico importado do
/// Kindle, e as sessões do X3 vêm de [sessoes] (o export).
#[allow(clippy::too_many_arguments)]
pub fn livro(
    doc: &str, progress: &Value, stats: &Value, atividade: &Value, clippings: &Value, sobre: &Value, proximo: &Value, sessoes: &[Sessao], hoje: NaiveDate,
) -> Value {
    let livros = livros(progress);
    let Some(l) = livros.iter().find(|l| l.document == doc) else { return json!({"livro": Value::Null}) };
    let a = de::<AtividadeLivro>(atividade);
    let c = &stats["combined"];
    let do_x3 = com_canonicos(&livros, sessoes).iter().filter(|s| s.doc == doc).count() as f64;
    let n_sessoes = c["sessions"].as_f64().unwrap_or(0.0) + do_x3;
    let paginas = match (a.page_count, a.pages_read) {
        (Some(t), Some(p)) if t > 0 => Some(format!("{} de {t}", p.round() as i64)),
        _ => None,
    };
    // As páginas e o que falta primeiro; o tempo, inflado por livro aberto parado, por último.
    let dias_do_livro: Vec<(NaiveDate, f64)> = atividade["days"]
        .as_array()
        .into_iter()
        .flatten()
        .filter_map(|d| Some((dia(d["day"].as_str()?)?, d["pages"].as_f64().unwrap_or(0.0))))
        .collect();
    let terminado = a.completed || a.finished_at.is_some();
    let falta = (!terminado)
        .then(|| faltam(a.page_count.or(l.page_count), l.percentage, &dias_do_livro, hoje))
        .flatten()
        .map(faltam_texto);
    let mut cel: Vec<(String, Option<String>)> = if n_sessoes > 0.0 {
        let segundos: f64 = atividade["days"].as_array().into_iter().flatten().filter_map(|d| d["seconds"].as_f64()).sum();
        vec![
            ("Páginas impressas".into(), paginas),
            ("Faltam".into(), falta),
            ("Começou".into(), if a.start_manual { data(a.started_at) } else { data_utc(c["start_date"].as_i64()) }),
            ("Terminou".into(), if a.finish_manual { data(a.finished_at) } else { data_utc(c["finished_date"].as_i64()) }),
            ("Tempo lido".into(), Some(duracao(segundos))),
        ]
    } else if !atividade.is_null() && atividade.get("document").is_some() {
        let dias = a.days_to_finish.or_else(|| {
            let inicio = a.started_at?;
            if a.completed && a.finished_at.is_none() {
                return None;
            }
            let fim = a.finished_at.map(dia_de).unwrap_or(hoje);
            Some((fim - dia_de(inicio)).num_days().max(1))
        });
        vec![
            ("Páginas impressas".into(), Some(paginas.unwrap_or_else(|| "Desconhecido".into()))),
            ("Faltam".into(), falta),
            (if terminado { "Levou" } else { "Lendo há" }.into(), dias.map(dias_texto)),
            (if a.start_manual { "Começou" } else { "Primeiro sync" }.into(), data(a.started_at)),
            ("Terminou".into(), data(a.finished_at)),
        ]
    } else {
        Vec::new()
    };
    cel.retain(|(_, v)| v.is_some());
    let agora = agora_unix(hoje);
    let mut livro = resumo_livro(l, agora);
    livro["generos"] = json!(l.genres.iter().take(5).collect::<Vec<_>>());
    livro["humores"] = json!(l.moods.iter().filter(|m| !e_ritmo(m)).take(5).map(|m| json!({"nome": m, "emoji": emoji_humor(m)})).collect::<Vec<_>>());
    livro["ritmo"] = l.moods.iter().find(|m| e_ritmo(m)).map(|m| json!({"nome": m, "emoji": emoji_humor(m)})).unwrap_or(Value::Null);
    livro["avisos"] = json!(l.content_warnings);
    livro["serie"] = json!(l.series);
    livro["serie_posicao"] = json!(l.series_position);
    livro["ano"] = json!(l.release_year);
    livro["paginas"] = json!(l.page_count);
    livro["isbn"] = json!(l.isbn);
    livro["nota_pessoal"] = json!(l.user_rating);
    livro["nota"] = json!(l.rating.filter(|r| *r > 0.0).map(|r| format!("{r:.1}")));
    livro["aparelho"] = json!(l.device.clone().or_else(|| l.device_id.clone()));
    let posicao_serie = l.series_position.map(|p| if p.fract() == 0.0 { format!("{}", p as i64) } else { format!("{p:.1}") });
    livro["serie_texto"] = json!(l.series.as_ref().map(|s| match &posicao_serie {
        Some(p) => format!("{s}, livro {p}"),
        None => s.clone(),
    }));
    let atividade_dias: Vec<Value> = atividade["days"]
        .as_array()
        .into_iter()
        .flatten()
        .map(|d| {
            json!({
                "dia": d["day"],
                "rotulo": d["day"].as_str().and_then(dia).map(|x| rotulo_dia(x, hoje)),
                "paginas": d["pages"].as_f64().unwrap_or(0.0),
                "segundos": d["seconds"].as_f64(),
                "de": d["from"].as_f64().unwrap_or(0.0),
                "ate": d["to"].as_f64().unwrap_or(0.0),
            })
        })
        .collect();
    let mut seus: Vec<GrifoCru> = de::<Vec<GrifoCru>>(&clippings["items"]);
    seus.retain(|g| g.document == doc || g.document.is_empty());
    seus.sort_by_key(|g| std::cmp::Reverse(g.created_at.unwrap_or(0)));
    let posicao = |p: f64| if p.fract() == 0.0 { format!("{}", p as i64) } else { format!("{p:.1}") };
    let proximo = proximo["next"].as_object().map(|n| {
        json!({
            "serie": proximo["series"].as_str().map(str::to_string).or_else(|| l.series.clone()),
            "titulo": n.get("title").cloned().unwrap_or(Value::Null),
            "posicao": n.get("position").and_then(Value::as_f64).map(posicao),
            "ano": n.get("year").cloned().unwrap_or(Value::Null),
        })
    });
    json!({
        "livro": livro,
        "estatisticas": cel.into_iter().map(|(r, v)| bloco(&r, v.unwrap_or_default())).collect::<Vec<_>>(),
        "atividade": atividade_dias,
        "grifos": seus.iter().map(|g| grifo(g, hoje)).collect::<Vec<_>>(),
        "sobre": sobre["description"].as_str().filter(|s| !s.trim().is_empty()),
        "proximo": proximo,
    })
}

/// Os dados dos três widgets (`widget.js`), sem a capa.
pub fn widget(progress: &Value, resumo: &Value, atividade: &Value, metas: &Value, hoje: NaiveDate) -> Value {
    let (livros, resumo, atividade) = (livros(progress), de::<Resumo>(resumo), de::<Atividade>(atividade));
    let mostrados = da_biblioteca(&atividade, &livros);
    let terminados = terminados_no_ano(&mostrados, hoje.year());
    let paginas = paginas_lidas(&mostrados);
    let dias = dias_lidos(&resumo, &atividade, hoje);
    let (atual, maior) = sequencias(&dias, hoje);
    let estatistica = linha_do_inicio(atual as i64, paginas_do_dia(&atividade, hoje), terminados, hoje.year());
    let atual_livro = lendo(&livros).first().copied();
    let (rotulo, titulo, autor, percentual) = match atual_livro {
        Some(l) => ("CONTINUAR LENDO", l.nome(), l.author.clone().unwrap_or_default(), (l.percentage.unwrap_or(0.0) * 100.0).round() as i64),
        None => ("LIVROS", "Nada em leitura".to_string(), String::new(), -1),
    };
    json!({
        "rotulo": rotulo,
        "titulo": titulo,
        "autor": autor,
        "percentual": percentual,
        "estatistica": estatistica,
        "dias_lidos": dias.iter().map(|d| chave(*d)).collect::<Vec<_>>(),
        "historico_conhecido": resumo.anchor_day > 0 || !atividade.reading_days.is_empty(),
        "sequencia_atual": atual,
        "maior_sequencia": maior.max(resumo.streak.max(0) as u32),
        "meta": meta_do_ano(metas, hoje.year()),
        "terminados_ano": terminados,
        "paginas": paginas,
        "doc": atual_livro.map(|l| l.document.clone()),
        "capa_base64": Value::Null,
        "dia": chave(hoje),
    })
}

#[cfg(test)]
mod testes {
    use super::*;
    use chrono::NaiveDateTime;
    use serde_json::json;

    fn d(s: &str) -> NaiveDate {
        NaiveDate::parse_from_str(s, "%Y-%m-%d").unwrap()
    }

    /// Meio-dia em São Paulo do dia [s], em unix.
    fn meio_dia(s: &str) -> i64 {
        d(s).and_hms_opt(15, 0, 0).unwrap().and_utc().timestamp()
    }

    fn progress() -> Value {
        json!({"items": [
            {"document": "a", "aliases": ["a0"], "cover_url": "https://capas.exemplo/a.jpg", "title": "Livro A", "author": "Autora Um", "status": "reading", "percentage": 0.42, "timestamp": meio_dia("2026-12-20"), "genres": ["Ficção"], "moods": ["reflective", "slow-paced"], "device": "Kindle", "rating": 4.123, "series": "Série A", "series_position": 1},
            {"document": "b", "title": "", "filename": "livro-b.epub", "status": "reading", "percentage": 0.1, "timestamp": meio_dia("2026-12-21")},
            {"document": "c", "title": "Livro C", "status": "finished", "percentage": 1.0, "timestamp": meio_dia("2026-12-01"), "status_at": meio_dia("2026-12-02"), "genres": ["Ficção", "Ensaio"]},
            {"document": "e", "title": "Livro E", "status": "finished", "percentage": 1.0, "timestamp": meio_dia("2026-11-01"), "status_at": meio_dia("2026-12-15")},
            {"document": "p", "title": "Livro P", "status": "paused", "status_at": meio_dia("2026-10-01")},
            {"document": "x", "title": "Livro X", "status": "dnf", "moods": ["dark"]},
            {"document": "z", "title": "Sem status", "status": null}
        ]})
    }

    fn atividade() -> Value {
        json!({
            "books": [
                {"document": "a", "started_at": meio_dia("2026-12-10"), "page_count": 300, "pages_read": 40},
                {"document": "c", "finished_at": meio_dia("2026-12-02"), "completed": true, "page_count": 200, "pages_read": 200, "days_to_finish": 10},
                {"document": "e", "finished_at": meio_dia("2026-11-20"), "completed": true, "pages_read": 50}
            ],
            "days": [
                {"day": "2026-12-01", "pages": 30, "syncs": 2, "books": [{"document": "c", "pages": 30, "syncs": 2, "from": 0.8, "to": 0.95}]},
                {"day": "2026-12-02", "pages": 10, "syncs": 1, "books": [{"document": "c", "pages": 10, "syncs": 1, "from": 0.95, "to": 1.0}]},
                {"day": "2026-12-05", "pages": 0, "syncs": 1, "books": [{"document": "c", "pages": 0, "syncs": 1, "from": 1.0, "to": 1.0}]},
                {"day": "2026-12-10", "pages": 12, "syncs": 3, "books": [{"document": "a", "pages": 12, "syncs": 3, "from": 0.0, "to": 0.05}]},
                {"day": "2026-12-20", "pages": 8, "syncs": 2, "books": [{"document": "a", "pages": 8, "syncs": 2, "from": 0.38, "to": 0.42}, {"document": "b", "pages": 0, "syncs": 1, "from": 0.1, "to": 0.1}]}
            ],
            "reading_days": ["2026-12-01", "2026-12-02", "2026-12-05", "2026-12-10", "2026-12-20"]
        })
    }

    fn sem_tempo() -> Value {
        json!({"sessions": 0, "seconds": 0, "pages": 0, "tod": [0, 0, 0, 0], "dow": [0, 0, 0, 0, 0, 0, 0], "anchor_day": 0, "history_b64": "", "daily": [], "devices": []})
    }

    fn agora() -> DateTime<Utc> {
        DateTime::parse_from_rfc3339("2026-12-21T13:00:00Z").unwrap().with_timezone(&Utc) // 10h em São Paulo
    }

    #[test]
    fn biblioteca_ordena_como_o_painel() {
        let v = biblioteca(&progress(), &sem_tempo(), &atividade(), agora());
        assert_eq!(v["saudacao"], "Bom dia");
        let abas = v["abas"].as_array().unwrap();
        let ids: Vec<&str> = abas.iter().map(|a| a["id"].as_str().unwrap()).collect();
        assert_eq!(ids, ["lendo", "pausado", "terminado", "abandonado"]);
        let docs = |i: usize| abas[i]["livros"].as_array().unwrap().iter().map(|l| l["doc"].as_str().unwrap().to_string()).collect::<Vec<_>>();
        assert_eq!(docs(0), ["b", "a"], "lendo: sync mais recente primeiro");
        assert_eq!(docs(2), ["c", "e"], "terminados: pela data em que terminou");
        assert_eq!(abas[0]["total"], 2);
        assert_eq!(abas[0]["nome"], "Lendo");
        assert_eq!(abas[0]["livros"][0]["titulo"], "livro-b.epub");
        assert_eq!(abas[0]["livros"][0]["status"], "lendo");
        // Em páginas, com ou sem tempo medido.
        let topo = json!([{"valor": "1", "rotulo": "dias seguidos"}, {"valor": "290", "rotulo": "páginas lidas"}, {"valor": "2", "rotulo": "terminados"}]);
        assert_eq!(v["resumo"], topo);
        let com_tempo = json!({"sessions": 3, "seconds": 24000, "devices": [{"device": "CrossPoint"}], "daily": []});
        assert_eq!(biblioteca(&progress(), &com_tempo, &atividade(), agora())["resumo"], topo);
    }

    #[test]
    fn faltam_paginas_e_dias_no_ritmo_do_livro() {
        let hoje = d("2026-12-21");
        let dias = [(d("2026-12-01"), 50.0), (d("2026-12-15"), 30.0), (d("2026-12-20"), 12.0)];
        // 300 páginas a 60%: faltam 120; nos últimos 14 dias, 42 páginas: 3 por dia, 40 dias.
        assert_eq!(faltam(Some(300), Some(0.6), &dias, hoje), Some((120, Some(40))));
        // Começou dentro dos 14 dias: conta desde o primeiro dia lido (12 páginas em 2 dias).
        assert_eq!(faltam(Some(300), Some(0.6), &dias[2..], hoje), Some((120, Some(20))));
        assert_eq!(faltam(Some(300), Some(0.6), &[], hoje), Some((120, None)), "sem leitura, só as páginas");
        assert_eq!(faltam(Some(300), Some(0.6), &[(d("2026-01-01"), 1.0)], hoje), Some((120, None)), "mais de um ano: sem dias");
        assert_eq!(faltam(None, Some(0.6), &dias, hoje), None);
        assert_eq!(faltam(Some(300), Some(1.0), &dias, hoje), None);
        assert_eq!(faltam_texto((120, Some(40))), "120 páginas · ~40 dias");
        assert_eq!(faltam_texto((1, None)), "1 página");
    }

    #[test]
    fn inicio_pega_o_lido_por_ultimo_e_nada_quando_vazio() {
        let v = inicio(&progress(), &sem_tempo(), &atividade(), d("2026-12-21"));
        assert_eq!(v["linha"], "🔥 1 dia · 2 em 2026", "a mesma linha do widget, pronta");
        assert_eq!(v["faltam"], Value::Null, "o livro b não tem total de páginas");
        assert_eq!(inicio(&progress(), &sem_tempo(), &atividade(), d("2026-12-20"))["linha"], "🔥 1 dia · 8 páginas hoje · 2 em 2026");
        assert_eq!(v["livro"]["doc"], "b");
        assert_eq!(v["sequencia"], 1);
        assert_eq!(v["ano"], 2026);
        assert_eq!(v["terminados_ano"], 2);
        let vazio = inicio(&json!({"items": []}), &sem_tempo(), &json!({}), d("2026-12-21"));
        assert_eq!(vazio["livro"], Value::Null);
        assert_eq!(vazio["sequencia"], 0);
        assert_eq!(vazio["hoje_paginas"], json!(0), "inteiro, sem -0.0");
        // O livro a (300 páginas, 42%): 20 páginas de 10 a 21/12, 12 dias.
        let so_a = json!({"items": [progress()["items"][0].clone()]});
        assert_eq!(inicio(&so_a, &sem_tempo(), &atividade(), d("2026-12-21"))["faltam"], "faltam 174 páginas · ~105 dias");
    }

    #[test]
    fn grifos_agrupa_por_livro_e_grifo_do_dia_nulo_sem_grifos() {
        let clippings = json!({"items": [
            {"document": "a", "id": "1", "text": "Primeiro", "chapter": "Cap. 1", "created_at": meio_dia("2026-12-20")},
            {"document": "c", "id": "2", "text": "Segundo", "note": "nota minha", "created_at": meio_dia("2026-12-19")},
            {"document": "a", "id": "3", "text": "Terceiro", "created_at": meio_dia("2026-12-18")},
            {"document": "sumiu", "id": "4", "text": "De livro que não está na biblioteca"}
        ]});
        let v = grifos(&progress(), &clippings, d("2026-12-21"));
        let livros = v["livros"].as_array().unwrap();
        assert_eq!(livros.len(), 2);
        assert_eq!(livros[0]["livro"]["doc"], "a");
        assert_eq!(livros[0]["grifos"].as_array().unwrap().len(), 2);
        assert!(v["do_dia"]["id"].is_string());
        assert_eq!(v["livros"][1]["grifos"][0]["nota"], "nota minha");
        let vazio = grifos(&progress(), &json!({"items": []}), d("2026-12-21"));
        assert_eq!(vazio["do_dia"], Value::Null);
        assert_eq!(vazio["livros"], json!([]));
    }

    #[test]
    fn linha_do_tempo_pagina_21_dias_e_esconde_reabertura_depois_de_terminar() {
        let v = linha_do_tempo(&progress(), &atividade(), &Value::Null, 0, d("2026-12-21"));
        let dias: Vec<&str> = v["dias"].as_array().unwrap().iter().map(|x| x["dia"].as_str().unwrap()).collect();
        // 2026-12-05: só reabriu "c", já terminado: fora.
        assert_eq!(dias, ["2026-12-20", "2026-12-10", "2026-12-02", "2026-12-01"]);
        let ev = |dia: usize, i: usize| v["dias"][dia]["eventos"][i].clone();
        assert_eq!(ev(0, 0)["texto"], "Leu 8 páginas · 38% a 42%");
        assert_eq!(ev(0, 1)["texto"], "Abriu em 10%");
        assert_eq!((ev(0, 0)["tem_capa"].clone(), ev(0, 1)["tem_capa"].clone()), (json!(true), json!(false)));
        assert_eq!(ev(1, 0)["texto"], "Começou a ler");
        assert_eq!(ev(1, 0)["detalhe"], "Leu 12 páginas · 0% a 5%");
        assert_eq!(ev(2, 0)["texto"], "Terminou");
        assert_eq!(ev(2, 0)["terminado"], true);
        assert_eq!(v["mais"], false);
        assert_eq!(v["lendo"][0]["doc"], "b");

        // 30 dias de leitura: 21 na primeira página, 9 na segunda.
        let dias: Vec<Value> = (1..=30)
            .map(|i| json!({"day": format!("2026-11-{i:02}"), "pages": 1, "syncs": 1, "books": [{"document": "a", "pages": 1, "syncs": 1, "from": 0.1, "to": 0.2}]}))
            .collect();
        let muita = json!({"books": [], "days": dias});
        let p0 = linha_do_tempo(&progress(), &muita, &Value::Null, 0, d("2026-12-21"));
        assert_eq!(p0["dias"].as_array().unwrap().len(), 21);
        assert_eq!(p0["mais"], true);
        let p1 = linha_do_tempo(&progress(), &muita, &Value::Null, 1, d("2026-12-21"));
        assert_eq!(p1["dias"].as_array().unwrap().len(), 9);
        assert_eq!(p1["mais"], false);
    }

    #[test]
    fn linha_do_tempo_mostra_o_tempo_medido_e_nao_repete_a_porcentagem() {
        let v = linha_do_tempo(&progress(), &atividade(), &por_livro(), 0, d("2026-12-21"));
        let ev = |i: usize| v["dias"][0]["eventos"][i]["texto"].clone();
        assert_eq!(ev(0), "Leu 8 páginas · 38% a 42%", "o tempo não aparece");
        assert_eq!(ev(1), "Leu em 10%", "leu 10 min no Kindle ou no X3 sem a porcentagem andar: não é só abriu");

        let dia = |pages: f64| {
            json!({"books": [], "days": [{"day": "2026-12-20", "pages": pages, "syncs": 1,
            "books": [{"document": "a", "pages": pages, "syncs": 1, "from": 0.131, "to": 0.134}]}]})
        };
        let texto = |at: Value| linha_do_tempo(&progress(), &at, &Value::Null, 0, d("2026-12-21"))["dias"][0]["eventos"][0]["texto"].clone();
        assert_eq!(texto(dia(0.0)), "Abriu em 13%", "andou menos de 1 ponto: nada de 13% a 13%");
        assert_eq!(texto(dia(1.0)), "Leu 1 página · em 13%");
    }

    #[test]
    fn estatisticas_calendario_mes_e_ano() {
        let mes = estatisticas(&progress(), &sem_tempo(), &atividade(), "mes", 0, d("2026-12-21"));
        let semanas = mes["calendario"]["semanas"].as_array().unwrap();
        // Dezembro de 2026: de segunda 30/11 a domingo 3/1.
        assert_eq!(semanas.len(), 5);
        assert_eq!(semanas[0][0]["dia"], "2026-11-30");
        assert_eq!(semanas[0][0]["nivel"], -1, "fora do mês");
        assert_eq!(semanas[0][1]["dia"], "2026-12-01");
        assert!(semanas[0][1]["nivel"].as_i64().unwrap() >= 1);
        assert_eq!(semanas[0][3]["nivel"], 0, "3/12, dia sem leitura");
        assert_eq!(semanas[3][3]["nivel"], -1, "24/12 ainda não chegou");
        assert_eq!(mes["calendario"]["rotulo"], "dezembro de 2026");
        assert_eq!(mes["calendario"]["titulo_mao"], "Meu mês");
        assert_eq!(mes["calendario"]["resumo"][0], json!({"rotulo": "dias de leitura", "valor": "5"}));

        let ano = estatisticas(&progress(), &sem_tempo(), &atividade(), "ano", 0, d("2026-12-21"));
        let semanas = ano["calendario"]["semanas"].as_array().unwrap();
        assert_eq!(semanas.len(), 52);
        assert_eq!(semanas[51][0]["dia"], "2026-12-21");
        assert!(semanas.iter().all(|s| s.as_array().unwrap().len() == 7));

        let antes = estatisticas(&progress(), &sem_tempo(), &atividade(), "mes", 1, d("2026-12-21"));
        assert_eq!(antes["calendario"]["rotulo"], "novembro de 2026");
        assert_eq!(antes["calendario"]["titulo_mao"], "Meu novembro");
    }

    #[test]
    fn estatisticas_resumo_geral_e_gostos() {
        let v = estatisticas(&progress(), &sem_tempo(), &atividade(), "ano", 0, d("2026-12-21"));
        let rotulos: Vec<&str> = v["resumo"].as_array().unwrap().iter().map(|t| t["rotulo"].as_str().unwrap()).collect();
        // Em páginas e livros, cada um dizendo o período quando não é desde sempre; sem tempo medido, sem o tempo.
        assert_eq!(
            rotulos,
            [
                "Páginas lidas",
                "Páginas por dia (7 dias)",
                "Livros terminados",
                "Terminados em 2026",
                "Lendo agora",
                "Média para terminar",
                "Sequência atual",
                "Maior sequência"
            ]
        );
        let bloco = |r: &str| v["resumo"].as_array().unwrap().iter().find(|t| t["rotulo"] == r).unwrap()["valor"].clone();
        assert_eq!(bloco("Páginas lidas"), "290");
        assert_eq!(bloco("Páginas por dia (7 dias)"), "1", "8 páginas em 7 dias");
        assert_eq!(bloco("Livros terminados"), "2");
        assert_eq!(bloco("Lendo agora"), "2");
        assert_eq!(bloco("Média para terminar"), "10 dias");
        for fora in ["meta", "paginas_por_semana", "paginas_e_livros", "tempo"] {
            assert!(v.get(fora).is_none(), "{fora} saiu da tela");
        }
        assert_eq!(v["terminados"][0]["doc"], "c");
        assert_eq!(v["generos"][0], json!({"nome": "Ficção", "total": 2}));
        assert_eq!(v["humores"], json!([{"nome": "reflective", "emoji": "🪞", "total": 1}]), "sem o ritmo e sem os abandonados");
        assert_eq!(v["ritmo"]["nome"], "slow-paced");
    }

    #[test]
    fn sem_tempo_medido_tempo_e_nulo() {
        let v = estatisticas(&progress(), &sem_tempo(), &atividade(), "ano", 0, d("2026-12-21"));
        assert_eq!(v["hora_do_dia"], Value::Null);
        assert_eq!(v["dia_da_semana"], Value::Null);
        let com = json!({"sessions": 4, "seconds": 7200, "pages": 80, "tod": [3600, 0, 3600, 0], "dow": [0, 0, 0, 0, 0, 0, 7200],
            "anchor_day": 9851, "history_b64": "AQ==", "daily": [{"date": "2026-12-21", "seconds": 1800}], "devices": [{"device": "Kindle"}]});
        let v = estatisticas(&progress(), &com, &atividade(), "ano", 0, d("2026-12-21"));
        let resumo = v["resumo"].as_array().unwrap();
        let rotulos: Vec<&str> = resumo.iter().map(|t| t["rotulo"].as_str().unwrap()).collect();
        assert_eq!(rotulos.last(), Some(&"Tempo lido"), "o tempo por último, sem sessões nem média em minutos");
        assert_eq!(rotulos.len(), 9);
        assert!(resumo.iter().any(|t| t == &json!({"rotulo": "Tempo lido", "valor": "2 h"})));
        assert!(resumo.iter().any(|t| t == &json!({"rotulo": "Sequência atual", "valor": "2 dias"})));
        assert_eq!(v["hora_do_dia"][0], json!({"rotulo": "Manhã", "segundos": 3600.0, "texto": "1 h"}));
        assert_eq!(v["dia_da_semana"].as_array().unwrap().len(), 7);
        assert_eq!(v["aparelhos"], json!(["Kindle"]));
    }

    /// Uma sessão do X3 que começou às [hora] de [dia] em São Paulo.
    fn sessao(doc: &str, dia_: &str, hora: &str, segundos: f64) -> Sessao {
        let local = NaiveDateTime::parse_from_str(&format!("{dia_} {hora}"), "%Y-%m-%d %H:%M").unwrap();
        Sessao {
            doc: doc.into(),
            inicio: local.and_utc().timestamp() + 3 * 3600,
            segundos,
            tz: -180,
        }
    }

    fn com_tempo() -> Value {
        json!({"sessions": 3, "seconds": 9000, "tod": [0, 0, 0, 0], "dow": [0, 0, 0, 0, 0, 0, 0], "devices": [{"device": "CrossPoint"}],
            "daily": [{"date": "2026-12-20", "seconds": 3600}, {"date": "2026-12-21", "seconds": 600}]})
    }

    fn por_livro() -> Value {
        json!({"books": [
            {"document": "a", "days": [{"day": "2026-12-20", "seconds": 3000, "pages": 8}, {"day": "2026-12-21", "seconds": 600}]},
            {"document": "b", "days": [{"day": "2026-12-20", "seconds": 600, "pages": 0}]}
        ]})
    }

    fn sessoes() -> Vec<Sessao> {
        vec![
            sessao("a", "2026-12-19", "23:30", 900.0),
            sessao("a", "2026-12-20", "17:04", 2400.0),
            sessao("a", "2026-12-20", "19:01", 95.0),
            sessao("a", "2026-12-20", "18:00", 12.0),
            sessao("a0", "2026-12-20", "20:30", 120.0),
            sessao("a", "2026-12-21", "08:00", 600.0),
        ]
    }

    #[test]
    fn dia_tem_tempo_paginas_e_os_livros_com_sessoes() {
        let s = sessoes();
        assert_eq!(docs_do_dia(&progress(), &atividade(), &s, d("2026-12-20")), ["a", "b"], "a0 é uma cópia juntada de a");
        let v = resumo_do_dia(&progress(), &com_tempo(), &atividade(), &por_livro(), &s, d("2026-12-20"), d("2026-12-21"));
        assert_eq!(v["dia"], "2026-12-20");
        assert_eq!(v["rotulo"], "Ontem");
        assert_eq!(v["data"], "dom, 20 dez");
        assert_eq!(v["hoje"], false);
        assert_eq!(v["anterior"], "2026-12-19");
        assert_eq!(v["seguinte"], "2026-12-21");
        assert_eq!(v.get("tempo"), None, "o dia é em páginas");
        assert_eq!(v["paginas"], 8);
        assert_eq!(
            v["livros"][0],
            json!({"doc": "a", "titulo": "Livro A", "tem_capa": true, "paginas": 8, "trecho": "38% a 42%"}),
            "só o total do livro, sem a lista de sessões"
        );
        assert_eq!(
            v["livros"][1],
            json!({"doc": "b", "titulo": "livro-b.epub", "tem_capa": false, "paginas": 0, "trecho": null}),
            "abriu sem andar, mas tem tempo: entra"
        );
        assert_eq!(v["livros"].as_array().unwrap().len(), 2);
    }

    #[test]
    fn dia_de_hoje_sem_leitura_e_primeiro_dia() {
        let s = sessoes();
        let hoje = resumo_do_dia(&progress(), &com_tempo(), &atividade(), &por_livro(), &s, d("2026-12-21"), d("2026-12-21"));
        assert_eq!(hoje["rotulo"], "Hoje");
        assert_eq!(hoje["data"], "seg, 21 dez");
        assert_eq!(hoje["hoje"], true);
        assert_eq!(hoje["seguinte"], Value::Null);
        assert_eq!(hoje["livros"][0]["doc"], "a", "livro só com sessão, sem sync no dia, entra");
        assert_eq!(hoje["livros"][0]["trecho"], Value::Null);

        let vazio = resumo_do_dia(&progress(), &com_tempo(), &atividade(), &json!({}), &s, d("2026-12-03"), d("2026-12-21"));
        assert_eq!(vazio["rotulo"], "qui, 3 dez");
        assert_eq!(vazio["paginas"], 0);
        assert_eq!(vazio["livros"], json!([]));

        let primeiro = resumo_do_dia(&progress(), &com_tempo(), &atividade(), &json!({}), &s, d("2026-12-01"), d("2026-12-21"));
        assert_eq!(primeiro["anterior"], Value::Null, "antes do primeiro dia lido não há para onde voltar");

        let sem = resumo_do_dia(&progress(), &sem_tempo(), &atividade(), &json!({}), &[], d("2026-12-20"), d("2026-12-21"));
        assert_eq!(sem["livros"].as_array().unwrap().len(), 1, "o livro que só abriu, sem tempo, fica fora");
    }

    #[test]
    fn livro_mostra_detalhes_e_estatisticas_sem_tempo() {
        let stats = json!({"combined": {"sessions": 0}});
        let ativ = json!({"document": "a", "started_at": meio_dia("2026-12-10"), "page_count": 300, "pages_read": 40,
            "days": [{"day": "2026-12-10", "pages": 12, "seconds": 600, "from": 0.0, "to": 0.05}]});
        let clips = json!({"items": [{"document": "a", "id": "1", "text": "Trecho"}]});
        let v = livro(
            "a",
            &progress(),
            &stats,
            &ativ,
            &clips,
            &json!({"description": "Sobre o livro"}),
            &json!({"next": {"title": "Livro A2", "position": 2, "year": 2027}, "series": "Série A"}),
            &[],
            d("2026-12-21"),
        );
        assert_eq!(v["livro"]["titulo"], "Livro A");
        assert_eq!(v["livro"]["generos"], json!(["Ficção"]));
        assert_eq!(v["livro"]["aparelho"], "Kindle");
        assert_eq!(v["livro"]["nota"], "4.1");
        assert_eq!(v["livro"]["serie_texto"], "Série A, livro 1");
        assert_eq!(v["livro"]["humores"], json!([{"nome": "reflective", "emoji": "🪞"}]));
        assert_eq!(v["estatisticas"][0], json!({"rotulo": "Páginas impressas", "valor": "40 de 300"}));
        assert_eq!(v["estatisticas"][1], json!({"rotulo": "Faltam", "valor": "174 páginas · ~174 dias"}), "12 páginas em 12 dias");
        assert_eq!(v["estatisticas"][2], json!({"rotulo": "Lendo há", "valor": "11 dias"}));
        assert_eq!(v["grifos"][0]["texto"], "Trecho");
        assert_eq!(v["sobre"], "Sobre o livro");
        assert_eq!(v["proximo"], json!({"serie": "Série A", "titulo": "Livro A2", "posicao": "2", "ano": 2027}));
        assert_eq!(v["atividade"][0]["paginas"], 12.0);
        assert_eq!(livro("nao-existe", &progress(), &stats, &ativ, &clips, &json!({}), &json!({}), &[], d("2026-12-21"))["livro"], Value::Null);
    }

    #[test]
    fn livro_com_tempo_soma_o_kindle_e_as_sessoes_do_x3() {
        // A ficha do crosspoint (`stats/books/:doc`) só traz o histórico importado do Kindle; o X3 fica nas
        // sessões do export. A atividade de cada dia já soma os dois, como no calendário e no cartão do dia.
        let stats = json!({"combined": {"sessions": 6, "seconds": 770, "pages": 16, "start_date": meio_dia("2026-12-20")}});
        let ativ = json!({"document": "a", "started_at": meio_dia("2026-12-20"), "start_manual": true, "page_count": 304, "pages_read": 32,
            "days": [{"day": "2026-12-20", "pages": 8, "seconds": 3300}, {"day": "2026-12-21", "pages": 8, "seconds": 3000}]});
        let s = [
            sessao("a", "2026-12-20", "17:04", 2400.0),
            sessao("a0", "2026-12-21", "08:00", 2900.0),
            sessao("b", "2026-12-21", "09:00", 60.0),
        ];
        let v = livro("a", &progress(), &stats, &ativ, &json!({}), &json!({}), &json!({}), &s, d("2026-12-21"));
        let rotulos: Vec<&str> = v["estatisticas"].as_array().unwrap().iter().map(|b| b["rotulo"].as_str().unwrap()).collect();
        assert_eq!(rotulos, ["Páginas impressas", "Faltam", "Começou", "Tempo lido"], "as páginas primeiro, o tempo por último, sem sessões");
        assert_eq!(v["estatisticas"][0]["valor"], "32 de 304");
        assert_eq!(v["estatisticas"][1]["valor"], "176 páginas · ~22 dias", "8 páginas por dia");
        assert_eq!(v["estatisticas"][3]["valor"], "1 h 45 min", "3300 + 3000 s da atividade, não os 770 s do Kindle");
    }

    #[test]
    fn compartilhar_ano_mes_e_semana_como_o_painel() {
        let numero = |v: &Value, i: usize| (v["numeros"][i]["rotulo"].as_str().unwrap().to_string(), v["numeros"][i]["valor"].as_str().unwrap().to_string());
        let ano = compartilhar(&progress(), &sem_tempo(), &atividade(), "ano", 0, d("2026-12-21"));
        assert_eq!(ano["titulo"], "2026 em livros");
        assert_eq!(numero(&ano, 0), ("terminados em 2026".into(), "2".into()));
        assert_eq!(numero(&ano, 1), ("páginas lidas".into(), "60".into()));
        assert_eq!(numero(&ano, 2), ("dias lidos".into(), "4".into()), "sem tempo medido: os dias com páginas");
        assert_eq!(ano["capas"], json!(["c", "e", "a", "b"]), "terminados primeiro, depois os lidos, do mais novo");
        assert_eq!(ano["grafico"]["rotulo"], "PÁGINAS POR MÊS");
        let barras = ano["grafico"]["barras"].as_array().unwrap();
        assert_eq!(barras.len(), 12);
        assert_eq!(barras[11], json!({"paginas": 60, "atual": true}));
        assert_eq!(barras[10], json!({"paginas": 0, "atual": false}));
        assert_eq!(ano["texto"], "Meu 2026 em livros: 2 terminados, 60 páginas lidas. Registrado com o CrossPoint Sync.");
        assert_eq!(ano["pode_voltar"], false, "nada lido antes de 2026");

        let mes = compartilhar(&progress(), &sem_tempo(), &atividade(), "mes", 0, d("2026-12-21"));
        assert_eq!(mes["titulo"], "Dezembro em livros");
        assert_eq!(numero(&mes, 0), ("terminados em dezembro".into(), "1".into()));
        assert_eq!(mes["grafico"]["rotulo"], "PÁGINAS POR DIA");
        assert_eq!(mes["grafico"]["barras"].as_array().unwrap().len(), 31);
        assert_eq!(mes["grafico"]["barras"][20]["atual"], true);
        assert_eq!(mes["grafico"]["barras"][0]["paginas"], 30);

        let semana = compartilhar(&progress(), &sem_tempo(), &atividade(), "semana", 0, d("2026-12-21"));
        assert_eq!(semana["titulo"], "Esta semana em livros");
        assert_eq!(numero(&semana, 0), ("terminados nesta semana".into(), "0".into()));
        assert_eq!(semana["grafico"]["barras"].as_array().unwrap().len(), 7);
        assert_eq!(semana["pode_voltar"], true);
        let passada = compartilhar(&progress(), &sem_tempo(), &atividade(), "semana", 1, d("2026-12-21"));
        assert_eq!(passada["titulo"], "Semana passada em livros");
        assert_eq!(numero(&passada, 0), ("terminados na semana passada".into(), "0".into()));
        assert_eq!(numero(&passada, 1), ("páginas lidas".into(), "8".into()));
        assert_eq!(passada["grafico"]["barras"][6], json!({"paginas": 8, "atual": false}));
        let antiga = compartilhar(&progress(), &sem_tempo(), &atividade(), "semana", 2, d("2026-12-21"));
        assert_eq!(antiga["titulo"], "Semana de 7 dez em livros");
    }

    #[test]
    fn compartilhar_com_tempo_mostra_dias_e_sequencia() {
        let com = json!({"seconds": 9000, "anchor_day": 0, "history_b64": "", "devices": [],
            "daily": [{"date": "2026-12-20", "seconds": 3600}, {"date": "2026-12-21", "seconds": 2922}, {"date": "2025-12-01", "seconds": 999}]});
        let ano = compartilhar(&progress(), &com, &atividade(), "ano", 0, d("2026-12-21"));
        assert_eq!(ano["numeros"][2], json!({"rotulo": "dias lidos", "valor": "4"}), "os dias com páginas, não as horas");
        assert_eq!(ano["numeros"][3]["rotulo"], "dias seguidos");
        let antes = compartilhar(&progress(), &com, &atividade(), "semana", 1, d("2026-12-21"));
        assert_eq!(antes["numeros"][3], json!({"rotulo": "maior sequência", "valor": "1"}));
    }

    #[test]
    fn widget_tem_a_linha_do_inicio_com_as_paginas_de_hoje() {
        let com = json!({"sessions": 4, "seconds": 7200, "tod": [0, 0, 0, 0], "dow": [0, 0, 0, 0, 0, 0, 0],
            "anchor_day": 9851, "history_b64": "AQ==", "daily": [{"date": "2026-12-21", "seconds": 2922}], "devices": []});
        let v = widget(&progress(), &com, &atividade(), &json!({}), d("2026-12-20"));
        let n = v["sequencia_atual"].as_i64().unwrap();
        assert_eq!(v["estatistica"], format!("🔥 {n} {} · 8 páginas hoje · 2 em 2026", if n == 1 { "dia" } else { "dias" }));
    }

    #[test]
    fn widget_sem_livro_tem_percentual_menos_um() {
        let v = widget(&json!({"items": []}), &sem_tempo(), &json!({}), &json!({}), d("2026-12-21"));
        assert_eq!(v["percentual"], -1);
        assert_eq!(v["titulo"], "Nada em leitura");
        assert_eq!(v["doc"], Value::Null);
        let v = widget(&progress(), &sem_tempo(), &atividade(), &json!({"goals": [{"year": 2026, "target": 5, "completed": 2}]}), d("2026-12-21"));
        assert_eq!(v["rotulo"], "CONTINUAR LENDO");
        assert_eq!(v["doc"], "b");
        assert_eq!(v["percentual"], 10);
        assert_eq!(
            v["estatistica"],
            format!("🔥 {} · 2 em 2026", dias_texto(v["sequencia_atual"].as_i64().unwrap())),
            "a linha do card do Início, sem o tempo zerado"
        );
        assert_eq!(v["dias_lidos"].as_array().unwrap().len(), 5);
        assert_eq!(v["meta"], json!({"ano": 2026, "alvo": 5, "feitos": 2}));
        assert_eq!(v["dia"], "2026-12-21");
    }
}
