//! Os lembretes (`familia:lembretes`): de quem criou; compartilhado, a família toda vê, edita e marca como feito.
//! Com repetição, cada "feito" leva à próxima data da série, contada do dia em que ela começou.

use chrono::{Datelike, NaiveDate};
use rusqlite::Connection;
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};

use super::{Contexto, gravar, ler, novo_id};
use crate::bancos::Erro;

pub(crate) const CHAVE: &str = "familia:lembretes";

/// Quantos dias à frente o Início mostra (os atrasados sempre).
const JANELA: i64 = 7;

const REPETICOES: [&str; 3] = ["nunca", "mensal", "anual"];

#[derive(Clone, Debug, Deserialize, Serialize)]
pub struct Lembrete {
    pub id: String,
    pub dono: String,
    pub titulo: String,
    /// O primeiro dia da série (`YYYY-MM-DD`).
    pub inicio: String,
    /// O próximo dia em aberto (`YYYY-MM-DD`).
    pub dia: String,
    pub repetir: String,
    pub compartilhado: bool,
}

fn data(texto: &str) -> Option<NaiveDate> {
    NaiveDate::parse_from_str(texto, "%Y-%m-%d").ok()
}

fn texto(d: NaiveDate) -> String {
    d.format("%Y-%m-%d").to_string()
}

/// [inicio] mais [meses], com o dia limitado ao fim do mês.
fn mais_meses(inicio: NaiveDate, meses: i32) -> NaiveDate {
    let total = inicio.year() * 12 + inicio.month0() as i32 + meses;
    let (ano, mes) = (total.div_euclid(12), total.rem_euclid(12) as u32 + 1);
    let ultimo = NaiveDate::from_ymd_opt(ano, mes, 1)
        .and_then(|d| d.checked_add_months(chrono::Months::new(1)))
        .and_then(|d| d.pred_opt());
    let ultimo = ultimo.map(|d| d.day()).unwrap_or(28);
    NaiveDate::from_ymd_opt(ano, mes, inicio.day().min(ultimo)).expect("dia válido")
}

/// A primeira data da série que começa em [inicio] depois de [depois_de]; `None` sem repetição.
pub fn proxima(inicio: NaiveDate, depois_de: NaiveDate, repetir: &str) -> Option<NaiveDate> {
    let passo = match repetir {
        "mensal" => 1,
        "anual" => 12,
        _ => return None,
    };
    (1..).map(|k| mais_meses(inicio, k * passo)).find(|d| *d > depois_de)
}

/// Os do usuário e os compartilhados por alguém da família dele.
pub fn visiveis<'a>(todos: &'a [Lembrete], usuario: &str, familia: &[String]) -> Vec<&'a Lembrete> {
    todos.iter().filter(|l| l.dono == usuario || (l.compartilhado && familia.contains(&l.dono))).collect()
}

/// Com quem é o dono, se é de quem pede e quantos dias faltam (negativo: atrasado).
fn como_json(l: &Lembrete, ctx: &Contexto) -> Value {
    let mut v = serde_json::to_value(l).expect("JSON");
    v["dono_nome"] = json!(ctx.nome_de(&l.dono));
    v["meu"] = json!(l.dono == ctx.usuario);
    v["dias"] = json!(data(&l.dia).map(|d| (d - ctx.hoje).num_days()));
    v
}

fn ordenados<'a>(todos: &'a [Lembrete], ctx: &Contexto) -> Vec<&'a Lembrete> {
    let mut v = visiveis(todos, &ctx.usuario, &ctx.usuarios());
    v.sort_by(|a, b| (&a.dia, &a.titulo).cmp(&(&b.dia, &b.titulo)));
    v
}

/// Para o Início: os visíveis até [JANELA] dias à frente (os atrasados também).
pub fn proximos(todos: &[Lembrete], ctx: &Contexto) -> Vec<Value> {
    ordenados(todos, ctx)
        .into_iter()
        .map(|l| como_json(l, ctx))
        .filter(|v| v["dias"].as_i64().is_some_and(|d| d <= JANELA))
        .collect()
}

/// Cada lembrete visível em cada dia dele entre [de] e [ate]: o dia em aberto e, com repetição, os seguintes
/// da série. Por dia e título; cada um com o seu dia em `ocorrencia` (e os `dias` até ele), e o `dia` em aberto
/// de sempre, para editar a série e marcar feito só nele.
pub fn ocorrencias(todos: &[Lembrete], ctx: &Contexto, de: NaiveDate, ate: NaiveDate) -> Vec<Value> {
    let mut v: Vec<(NaiveDate, Value)> = Vec::new();
    for l in ordenados(todos, ctx) {
        let (Some(inicio), Some(aberto)) = (data(&l.inicio), data(&l.dia)) else { continue };
        let mut dia = Some(aberto);
        while let Some(d) = dia.filter(|d| *d <= ate) {
            if d >= de {
                let mut j = como_json(l, ctx);
                j["ocorrencia"] = json!(texto(d));
                j["dias"] = json!((d - ctx.hoje).num_days());
                v.push((d, j));
            }
            dia = proxima(inicio, d, &l.repetir);
        }
    }
    v.sort_by(|(a, x), (b, y)| (a, x["titulo"].as_str()).cmp(&(b, y["titulo"].as_str())));
    v.into_iter().map(|(_, j)| j).collect()
}

/// Os dias com lembrete visível entre [de] e [ate], sem repetir (o widget do calendário), os da série também.
pub fn dias(todos: &[Lembrete], ctx: &Contexto, de: NaiveDate, ate: NaiveDate) -> Vec<String> {
    let mut v: Vec<String> =
        ocorrencias(todos, ctx, de, ate).into_iter().filter_map(|j| j["ocorrencia"].as_str().map(str::to_string)).collect();
    v.dedup();
    v
}

pub fn listar(con: &Connection, ctx: &Contexto) -> Result<Vec<Value>, Erro> {
    let todos: Vec<Lembrete> = ler(con, CHAVE)?;
    Ok(ordenados(&todos, ctx).into_iter().map(|l| como_json(l, ctx)).collect())
}

/// Novo (sem `id`, ou com um `id` que não existe mais: o "desfazer" de um feito) ou edição. Na edição só o dono
/// muda o compartilhamento; mudar o dia recomeça a série nele, a não ser que venha o `inicio`.
pub fn salvar(con: &Connection, ctx: &Contexto, a: &Value) -> Result<String, Erro> {
    let titulo = a["titulo"].as_str().unwrap_or("").trim().to_string();
    if titulo.is_empty() {
        return Err(Erro::Argumento("titulo".into()));
    }
    let dia = a["dia"].as_str().and_then(data).ok_or_else(|| Erro::Argumento("dia".into()))?;
    let repetir = a["repetir"].as_str().unwrap_or("nunca");
    if !REPETICOES.contains(&repetir) {
        return Err(Erro::Argumento("repetir".into()));
    }
    let inicio = a["inicio"].as_str().and_then(data);
    let compartilhado = a["compartilhado"].as_bool().unwrap_or(false);
    let mut todos: Vec<Lembrete> = ler(con, CHAVE)?;
    let id = a["id"].as_str().filter(|i| !i.is_empty());
    let familia = ctx.usuarios();
    let id = match id.and_then(|i| todos.iter().position(|l| l.id == i)) {
        Some(i) => {
            let l = &mut todos[i];
            if !(l.dono == ctx.usuario || (l.compartilhado && familia.contains(&l.dono))) {
                return Err(Erro::Negado);
            }
            if texto(dia) != l.dia {
                l.inicio = texto(inicio.unwrap_or(dia));
            } else if let Some(i) = inicio {
                l.inicio = texto(i);
            }
            l.titulo = titulo;
            l.dia = texto(dia);
            l.repetir = repetir.to_string();
            if l.dono == ctx.usuario {
                l.compartilhado = compartilhado;
            }
            l.id.clone()
        }
        None => {
            let dono = a["dono"].as_str().filter(|d| familia.iter().any(|f| f == d)).unwrap_or(&ctx.usuario).to_string();
            let id = id.map(str::to_string).unwrap_or_else(novo_id);
            let inicio = texto(inicio.unwrap_or(dia));
            todos.push(Lembrete {
                id: id.clone(),
                dono,
                titulo,
                inicio,
                dia: texto(dia),
                repetir: repetir.to_string(),
                compartilhado,
            });
            id
        }
    };
    gravar(con, CHAVE, &todos)?;
    Ok(id)
}

fn achar<'a>(todos: &'a mut [Lembrete], ctx: &Contexto, id: &str) -> Result<&'a mut Lembrete, Erro> {
    let familia = ctx.usuarios();
    let l = todos.iter_mut().find(|l| l.id == id).ok_or_else(|| Erro::NaoExiste(id.to_string()))?;
    if l.dono == ctx.usuario || (l.compartilhado && familia.contains(&l.dono)) { Ok(l) } else { Err(Erro::NaoExiste(id.to_string())) }
}

/// Sem repetição sai; com repetição vai para a próxima data. Devolve como era, para desfazer com [salvar].
pub fn feito(con: &Connection, ctx: &Contexto, id: &str) -> Result<Value, Erro> {
    let mut todos: Vec<Lembrete> = ler(con, CHAVE)?;
    let l = achar(&mut todos, ctx, id)?;
    let antes = como_json(l, ctx);
    match (data(&l.inicio), data(&l.dia)) {
        (Some(inicio), Some(dia)) if l.repetir != "nunca" => {
            l.dia = texto(proxima(inicio, dia, &l.repetir).expect("com repetição"));
        }
        _ => todos.retain(|l| l.id != id),
    }
    gravar(con, CHAVE, &todos)?;
    Ok(antes)
}

/// Só o dono apaga.
pub fn apagar(con: &Connection, ctx: &Contexto, id: &str) -> Result<(), Erro> {
    let mut todos: Vec<Lembrete> = ler(con, CHAVE)?;
    if achar(&mut todos, ctx, id)?.dono != ctx.usuario {
        return Err(Erro::Negado);
    }
    todos.retain(|l| l.id != id);
    gravar(con, CHAVE, &todos)
}

/// `lembretes.*`: a resposta e se gravou.
pub fn chamar(con: &Connection, ctx: &Contexto, m: &str, a: &Value) -> Result<(Value, bool), Erro> {
    let id = a["id"].as_str().unwrap_or("");
    match m {
        "lembretes.listar" => Ok((json!({"lembretes": listar(con, ctx)?}), false)),
        "lembretes.salvar" => Ok((json!({"id": salvar(con, ctx, a)?}), true)),
        "lembretes.feito" => Ok((json!({"antes": feito(con, ctx, id)?}), true)),
        "lembretes.apagar" => apagar(con, ctx, id).map(|_| (Value::Null, true)),
        "lembretes.dias" | "lembretes.ocorrencias" => {
            let (de, ate) = (a["de"].as_str().and_then(data), a["ate"].as_str().and_then(data));
            let (Some(de), Some(ate)) = (de, ate) else { return Err(Erro::Argumento("de e ate".into())) };
            let todos: Vec<Lembrete> = ler(con, CHAVE)?;
            Ok((
                if m == "lembretes.dias" {
                    json!({"dias": dias(&todos, ctx, de, ate)})
                } else {
                    json!({"lembretes": ocorrencias(&todos, ctx, de, ate)})
                },
                false,
            ))
        }
        _ => Err(Erro::NaoExiste(m.to_string())),
    }
}

#[cfg(test)]
mod testes {
    use super::*;
    use crate::familia::teste::{banco, ctx};
    use serde_json::json;

    fn d(s: &str) -> NaiveDate {
        NaiveDate::parse_from_str(s, "%Y-%m-%d").unwrap()
    }

    fn novo(con: &Connection, quem: &str, titulo: &str, dia: &str, repetir: &str, compartilhado: bool) -> String {
        let a = json!({"titulo": titulo, "dia": dia, "repetir": repetir, "compartilhado": compartilhado});
        salvar(con, &ctx(quem), &a).unwrap()
    }

    fn titulos(con: &Connection, quem: &str) -> Vec<String> {
        listar(con, &ctx(quem)).unwrap().iter().map(|l| l["titulo"].as_str().unwrap().to_string()).collect()
    }

    #[test]
    fn mensal_do_dia_31_nao_escorrega() {
        let i = d("2027-01-31");
        assert_eq!(proxima(i, d("2027-01-31"), "mensal"), Some(d("2027-02-28")));
        assert_eq!(proxima(i, d("2027-02-28"), "mensal"), Some(d("2027-03-31")));
        assert_eq!(proxima(i, d("2027-03-31"), "mensal"), Some(d("2027-04-30")));
    }

    #[test]
    fn anual_de_29_de_fevereiro() {
        let i = d("2028-02-29");
        assert_eq!(proxima(i, d("2028-02-29"), "anual"), Some(d("2029-02-28")));
        assert_eq!(proxima(i, d("2031-02-28"), "anual"), Some(d("2032-02-29")));
        assert_eq!(proxima(i, i, "nunca"), None);
    }

    #[test]
    fn so_o_dono_ve_o_nao_compartilhado() {
        let con = banco();
        novo(&con, "ana", "Dentista", "2027-03-12", "nunca", false);
        assert_eq!(titulos(&con, "ana"), ["Dentista"]);
        assert!(titulos(&con, "bia").is_empty());
    }

    #[test]
    fn deixar_de_compartilhar_some_para_a_outra() {
        let con = banco();
        let id = novo(&con, "ana", "Revisão do carro", "2027-03-12", "nunca", true);
        assert_eq!(titulos(&con, "bia"), ["Revisão do carro"]);
        // A outra pessoa edita, mas não tira o compartilhamento.
        salvar(&con, &ctx("bia"), &json!({"id": id, "titulo": "Revisão", "dia": "2027-03-12", "repetir": "nunca", "compartilhado": false})).unwrap();
        assert_eq!(titulos(&con, "bia"), ["Revisão"]);
        salvar(&con, &ctx("ana"), &json!({"id": id, "titulo": "Revisão", "dia": "2027-03-12", "repetir": "nunca", "compartilhado": false})).unwrap();
        assert!(titulos(&con, "bia").is_empty());
    }

    #[test]
    fn proximos_tem_os_atrasados_e_sete_dias() {
        let con = banco();
        for dia in ["2027-03-08", "2027-03-17", "2027-03-18"] {
            novo(&con, "ana", dia, dia, "nunca", false);
        }
        let todos: Vec<Lembrete> = ler(&con, CHAVE).unwrap();
        let p = proximos(&todos, &ctx("ana"));
        let vistos: Vec<(String, i64)> = p.iter().map(|l| (l["dia"].as_str().unwrap().into(), l["dias"].as_i64().unwrap())).collect();
        assert_eq!(vistos, [("2027-03-08".to_string(), -2), ("2027-03-17".to_string(), 7)]);
    }

    #[test]
    fn feito_sem_repeticao_sai_e_com_repeticao_avanca() {
        let con = banco();
        let uma = novo(&con, "ana", "Uma vez", "2027-03-10", "nunca", false);
        let mensal = novo(&con, "ana", "Aluguel", "2027-01-31", "mensal", false);
        let antes = feito(&con, &ctx("ana"), &uma).unwrap();
        assert_eq!(antes["titulo"], "Uma vez");
        feito(&con, &ctx("ana"), &mensal).unwrap();
        let lista = listar(&con, &ctx("ana")).unwrap();
        assert_eq!(lista.len(), 1);
        assert_eq!(lista[0]["dia"], "2027-02-28");
        // Desfazer: salvar o "antes" traz de volta, com o mesmo id.
        salvar(&con, &ctx("ana"), &antes).unwrap();
        assert_eq!(titulos(&con, "ana"), ["Aluguel", "Uma vez"]);
    }

    #[test]
    fn a_outra_pessoa_nao_apaga() {
        let con = banco();
        let id = novo(&con, "ana", "Mercado", "2027-03-11", "nunca", true);
        assert_eq!(apagar(&con, &ctx("bia"), &id).unwrap_err().codigo(), "negado");
        apagar(&con, &ctx("ana"), &id).unwrap();
        assert!(titulos(&con, "ana").is_empty());
    }

    #[test]
    fn a_lista_tambem_diz_quantos_dias_faltam() {
        let con = banco();
        novo(&con, "ana", "Longe", "2027-05-09", "nunca", false);
        assert_eq!(listar(&con, &ctx("ana")).unwrap()[0]["dias"], 60);
    }

    #[test]
    fn titulo_vazio_e_erro() {
        let con = banco();
        let a = json!({"titulo": " ", "dia": "2027-03-11", "repetir": "nunca", "compartilhado": false});
        assert_eq!(salvar(&con, &ctx("ana"), &a).unwrap_err().to_string(), "titulo");
    }

    #[test]
    fn ocorrencias_seguem_a_serie_sem_mudar_o_dia_em_aberto() {
        let con = banco();
        novo(&con, "ana", "Aluguel", "2027-03-05", "mensal", false);
        novo(&con, "ana", "Dentista", "2027-04-20", "nunca", false);
        novo(&con, "ana", "Fora", "2027-07-01", "nunca", false);
        let todos: Vec<Lembrete> = ler(&con, CHAVE).unwrap();
        let o = ocorrencias(&todos, &ctx("ana"), d("2027-03-01"), d("2027-05-31"));
        let vistos: Vec<(&str, &str, &str)> = o
            .iter()
            .map(|j| (j["titulo"].as_str().unwrap(), j["ocorrencia"].as_str().unwrap(), j["dia"].as_str().unwrap()))
            .collect();
        assert_eq!(
            vistos,
            [
                ("Aluguel", "2027-03-05", "2027-03-05"),
                ("Aluguel", "2027-04-05", "2027-03-05"),
                ("Dentista", "2027-04-20", "2027-04-20"),
                ("Aluguel", "2027-05-05", "2027-03-05"),
            ]
        );
        assert_eq!(o[1]["dias"], 26);
        assert_eq!(dias(&todos, &ctx("ana"), d("2027-04-01"), d("2027-04-30")), ["2027-04-05", "2027-04-20"]);
    }

    #[test]
    fn dias_do_widget_sem_repetir() {
        let con = banco();
        novo(&con, "ana", "A", "2027-03-11", "nunca", false);
        novo(&con, "ana", "B", "2027-03-11", "nunca", false);
        novo(&con, "bia", "C", "2027-03-12", "nunca", false);
        novo(&con, "ana", "D", "2027-06-01", "nunca", false);
        let todos: Vec<Lembrete> = ler(&con, CHAVE).unwrap();
        assert_eq!(dias(&todos, &ctx("ana"), d("2027-03-01"), d("2027-04-30")), ["2027-03-11"]);
    }
}
