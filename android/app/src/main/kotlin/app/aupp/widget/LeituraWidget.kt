// Port of crosspoint-sync's ReadingWidget.kt (app/src-tauri/gen/android),
// MIT License, Copyright (c) 2026 Justin Mitchell. The notice is kept in
// docs/licencas/crosspoint-sync.txt.
package app.aupp.widget

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.SharedPreferences
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.RectF
import android.os.Bundle
import android.util.Base64
import android.util.TypedValue
import android.view.View
import android.widget.RemoteViews
import app.aupp.MainActivity
import app.aupp.R
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL
import java.text.SimpleDateFormat
import java.util.Calendar
import java.util.Locale
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.math.max

/**
 * Livros widgets: the book being read, the reading streak and the year's
 * goal. The AUPP API does the sums (`GET /v1/livros/widget`); here only the
 * drawing and, as days pass with no network, the streak from the read days.
 *
 * Dart saves `livros_api`, `livros_token` and the last `livros_dados` in
 * home_widget's preferences when the app opens; Android's own updates (every
 * 30 min) fetch again in the background, and a failure keeps the last
 * drawing.
 */
open class LeituraWidget : AppWidgetProvider() {
    protected open val foco = "leitura"

    override fun onAppWidgetOptionsChanged(context: Context, manager: AppWidgetManager, id: Int, options: Bundle) {
        manager.updateAppWidget(id, desenhar(context, manager, id, foco))
    }

    override fun onReceive(context: Context, intent: Intent) {
        super.onReceive(context, intent)
        when (intent.action) {
            Intent.ACTION_DATE_CHANGED, Intent.ACTION_TIMEZONE_CHANGED, Intent.ACTION_TIME_CHANGED -> redesenhar(context)
        }
    }

    override fun onUpdate(context: Context, manager: AppWidgetManager, ids: IntArray) {
        ids.forEach { manager.updateAppWidget(it, desenhar(context, manager, it, foco)) }
        if (!buscando.compareAndSet(false, true)) return
        val pendente = goAsync()
        Thread {
            try {
                if (buscar(context)) redesenhar(context)
            } catch (e: Exception) {
                android.util.Log.w(AuppWidgetProvider.TAG, "Livros: mantém o último desenho", e)
            } finally {
                buscando.set(false)
                pendente.finish()
            }
        }.start()
    }

    companion object {
        private const val PREFS = "HomeWidgetPreferences"
        private const val DADOS = "livros_dados"
        private val trava = Any()
        private val buscando = AtomicBoolean(false)
        private val provedores = listOf(
            LeituraWidget::class.java to "leitura",
            SequenciaWidget::class.java to "sequencia",
            MetaWidget::class.java to "meta",
        )

        private fun prefs(context: Context): SharedPreferences =
            context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

        private fun dia(c: Calendar = Calendar.getInstance()): String =
            SimpleDateFormat("yyyy-MM-dd", Locale.US).format(c.time)

        private fun ano(): Int = Calendar.getInstance().get(Calendar.YEAR)

        /** The streak as of today, from the read days, when the data is from an earlier day. */
        private fun sequenciaHoje(d: JSONObject): Int {
            if (d.optString("dia") == dia()) return d.optInt("sequencia_atual")
            val lista = d.optJSONArray("dias_lidos") ?: return 0
            val lidos = (0 until lista.length()).map { lista.optString(it) }.toSet()
            val cursor = Calendar.getInstance()
            if (!lidos.contains(dia(cursor))) cursor.add(Calendar.DATE, -1)
            var n = 0
            while (lidos.contains(dia(cursor))) {
                n++
                cursor.add(Calendar.DATE, -1)
            }
            return n
        }

        /** GETs the widget from the AUPP API; true when there is something new to draw. */
        private fun buscar(context: Context): Boolean {
            val p = prefs(context)
            val api = p.getString("livros_api", null) ?: return false
            val token = p.getString("livros_token", null) ?: return false
            val conn = URL(api.trimEnd('/') + "/v1/livros/widget").openConnection() as HttpURLConnection
            conn.connectTimeout = 10_000
            conn.readTimeout = 15_000
            conn.setRequestProperty("Authorization", "Bearer $token")
            conn.setRequestProperty("Accept", "application/json")
            val texto = try {
                if (conn.responseCode != 200) return false
                conn.inputStream.bufferedReader().use { it.readText() }
            } finally {
                conn.disconnect()
            }
            val novo = JSONObject(texto)
            // Down or slow: the last drawing stays.
            if (novo.optString("situacao") == "fora_do_ar") return false
            synchronized(trava) { p.edit().putString(DADOS, texto).apply() }
            return true
        }

        fun redesenhar(context: Context) {
            val manager = AppWidgetManager.getInstance(context)
            provedores.forEach { (tipo, foco) ->
                manager.getAppWidgetIds(ComponentName(context, tipo)).forEach { id ->
                    manager.updateAppWidget(id, desenhar(context, manager, id, foco))
                }
            }
        }

        private fun capa(d: JSONObject): Bitmap? {
            val b64 = d.optString("capa_base64").takeIf { it.isNotEmpty() && it != "null" } ?: return null
            return runCatching {
                val bytes = Base64.decode(b64, Base64.DEFAULT)
                val src = BitmapFactory.decodeByteArray(bytes, 0, bytes.size) ?: return null
                val out = Bitmap.createBitmap(168, 252, Bitmap.Config.ARGB_8888)
                val escala = max(168f / src.width, 252f / src.height)
                val w = src.width * escala
                val h = src.height * escala
                Canvas(out).drawBitmap(src, null, RectF((168 - w) / 2, (252 - h) / 2, (168 + w) / 2, (252 + h) / 2), null)
                out
            }.getOrNull()
        }

        private fun desenhar(context: Context, manager: AppWidgetManager, id: Int, foco: String): RemoteViews {
            val v = RemoteViews(context.packageName, R.layout.livros_widget)
            val d = synchronized(trava) {
                prefs(context).getString(DADOS, null)?.let { runCatching { JSONObject(it) }.getOrNull() }
            }
            val opcoes = manager.getAppWidgetOptions(id)
            val estreito = opcoes.getInt(AppWidgetManager.OPTION_APPWIDGET_MIN_WIDTH, 250) < 220
            val alto = opcoes.getInt(AppWidgetManager.OPTION_APPWIDGET_MIN_HEIGHT, 110) >= 220
            val baixo = opcoes.getInt(AppWidgetManager.OPTION_APPWIDGET_MIN_HEIGHT, 110) < 145
            var destino = "0"
            for (oculto in listOf(R.id.livros_cover, R.id.livros_progress, R.id.livros_progress_row, R.id.livros_author, R.id.livros_history, R.id.livros_detail)) {
                v.setViewVisibility(oculto, View.GONE)
            }
            v.setTextViewText(R.id.livros_author, "")
            v.setTextViewText(R.id.livros_percent, "")
            v.setTextViewText(R.id.livros_stats, "")
            v.setTextViewTextSize(R.id.livros_title, TypedValue.COMPLEX_UNIT_SP, if (foco == "leitura") (if (alto) 22f else 16f) else (if (estreito) 28f else 36f))
            v.setInt(R.id.livros_title, "setMaxLines", if (alto) 4 else 2)
            fun aviso(titulo: String) {
                v.setTextViewText(R.id.livros_label, "LIVROS")
                v.setTextViewText(R.id.livros_title, titulo)
                v.setTextViewTextSize(R.id.livros_title, TypedValue.COMPLEX_UNIT_SP, 16f)
            }
            fun progresso(max: Int, valor: Int, texto: String) {
                v.setViewVisibility(R.id.livros_progress, View.VISIBLE)
                v.setViewVisibility(R.id.livros_progress_row, View.VISIBLE)
                v.setProgressBar(R.id.livros_progress, max, valor.coerceIn(0, max), false)
                v.setTextViewText(R.id.livros_percent, texto)
            }
            when {
                d == null -> aviso("Abra o AUPP")
                d.optString("situacao") == "sem_conta" -> aviso("Sem conta no sync")
                foco == "leitura" -> {
                    v.setTextViewText(R.id.livros_label, d.optString("rotulo"))
                    v.setTextViewText(R.id.livros_title, d.optString("titulo"))
                    if (!baixo && d.optString("autor").isNotEmpty()) {
                        v.setViewVisibility(R.id.livros_author, View.VISIBLE)
                        v.setTextViewText(R.id.livros_author, d.optString("autor"))
                    }
                    v.setTextViewText(R.id.livros_stats, d.optString("estatistica"))
                    v.setViewVisibility(R.id.livros_stats, if (baixo) View.GONE else View.VISIBLE)
                    val pct = d.optInt("percentual", -1)
                    if (pct >= 0) progresso(100, pct, "$pct%")
                    val bmp = if (!estreito) capa(d) else null
                    if (bmp != null) {
                        v.setViewVisibility(R.id.livros_cover, View.VISIBLE)
                        v.setImageViewBitmap(R.id.livros_cover, bmp)
                    }
                    if (!d.isNull("doc")) destino = "livro:" + d.optString("doc")
                    if (alto && d.optBoolean("historico_conhecido")) dias(context, v, d, 35)
                }
                foco == "sequencia" -> {
                    destino = "2"
                    v.setTextViewText(R.id.livros_label, "SEQUÊNCIA DE LEITURA")
                    if (d.optBoolean("historico_conhecido")) {
                        val n = sequenciaHoje(d)
                        val maior = max(n, d.optInt("maior_sequencia"))
                        v.setTextViewText(R.id.livros_title, "$n ${if (n == 1) "dia" else "dias"}")
                        v.setTextViewText(R.id.livros_stats, "Maior: $maior ${if (maior == 1) "dia" else "dias"}")
                        dias(context, v, d, if (alto) 35 else 7)
                    } else {
                        v.setTextViewText(R.id.livros_title, "Seus dias de leitura")
                        v.setTextViewTextSize(R.id.livros_title, TypedValue.COMPLEX_UNIT_SP, 18f)
                    }
                }
                else -> {
                    destino = "2"
                    val meta = d.optJSONObject("meta")?.takeIf { it.optInt("ano") == ano() }
                    if (meta == null) {
                        v.setTextViewText(R.id.livros_label, "META DE ${ano()}")
                        val t = d.optInt("terminados_ano")
                        v.setTextViewText(R.id.livros_title, "$t ${if (t == 1) "terminado" else "terminados"}")
                    } else {
                        val alvo = meta.optInt("alvo", 1).coerceAtLeast(1)
                        val feitos = meta.optInt("feitos")
                        val faltam = max(0, alvo - feitos)
                        v.setTextViewText(R.id.livros_label, "META DE ${ano()}")
                        v.setTextViewText(R.id.livros_title, "$feitos de $alvo")
                        v.setTextViewText(R.id.livros_author, "livros terminados")
                        v.setViewVisibility(R.id.livros_author, View.VISIBLE)
                        progresso(alvo, feitos, "")
                        v.setTextViewText(R.id.livros_stats, if (faltam == 0) "Meta cumprida" else "Faltam $faltam ${if (faltam == 1) "livro" else "livros"}")
                    }
                }
            }
            val abrir = Intent(context, MainActivity::class.java).apply {
                action = ACAO
                putExtra(EXTRA, destino)
                flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP
            }
            v.setOnClickPendingIntent(
                R.id.livros_root,
                PendingIntent.getActivity(context, 7000 + id, abrir, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE),
            )
            return v
        }

        /** The last [n] days, a week a row, the read ones filled. */
        private fun dias(context: Context, v: RemoteViews, d: JSONObject, n: Int) {
            val lista = d.optJSONArray("dias_lidos")
            val lidos = if (lista == null) emptySet() else (0 until lista.length()).map { lista.optString(it) }.toSet()
            v.setViewVisibility(R.id.livros_history, View.VISIBLE)
            v.removeAllViews(R.id.livros_history)
            for (semana in 0 until n / 7) {
                val linha = RemoteViews(context.packageName, R.layout.livros_history_row)
                for (dds in 0..6) {
                    val c = Calendar.getInstance().apply { add(Calendar.DATE, semana * 7 + dds - n + 1) }
                    val lido = lidos.contains(dia(c))
                    val cel = RemoteViews(context.packageName, R.layout.livros_day)
                    cel.setTextViewText(R.id.livros_day, c.get(Calendar.DAY_OF_MONTH).toString())
                    cel.setTextColor(R.id.livros_day, context.getColor(if (lido) R.color.livros_day_text else R.color.livros_ink))
                    cel.setInt(R.id.livros_day, "setBackgroundResource", if (lido) R.drawable.livros_day_read else R.drawable.livros_day_empty)
                    cel.setContentDescription(R.id.livros_day, "${dia(c)}: ${if (lido) "leu" else "sem leitura"}")
                    linha.addView(R.id.livros_history_row, cel)
                }
                v.addView(R.id.livros_history, linha)
            }
        }

        /** The intent action and extra MainActivity forwards to Dart as `livros:<destino>`. */
        const val ACAO = "app.aupp.LIVROS"
        const val EXTRA = "livros_destino"
    }
}

class SequenciaWidget : LeituraWidget() {
    override val foco = "sequencia"
}

class MetaWidget : LeituraWidget() {
    override val foco = "meta"
}
