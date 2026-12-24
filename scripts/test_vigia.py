"""Testes do vigia (scripts/vigia.py): python3 -m unittest scripts/test_vigia.py"""

import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent))
from vigia import guardar, passo, vivo  # noqa: E402

VAZIO = {"falhas": {}, "avisados": []}


class Vigia(unittest.TestCase):
    def test_uma_falha_so_nao_avisa(self):
        _, avisos = passo(VAZIO, {"AUPP": False, "livros": True})
        self.assertEqual(avisos, [])

    def test_duas_falhas_avisam_uma_vez_e_a_volta_tambem(self):
        caido = {"AUPP": False, "livros": True}
        e, _ = passo(VAZIO, caido)
        e, avisos = passo(e, caido)
        self.assertEqual(avisos, ["AUPP fora do ar"])
        e, avisos = passo(e, caido)
        self.assertEqual(avisos, [])
        e, avisos = passo(e, {"AUPP": True, "livros": True})
        self.assertEqual(avisos, ["AUPP voltou"])
        self.assertEqual(e, VAZIO)

    def test_a_falha_que_volta_antes_zera(self):
        e, _ = passo(VAZIO, {"AUPP": False})
        e, _ = passo(e, {"AUPP": True})
        _, avisos = passo(e, {"AUPP": False})
        self.assertEqual(avisos, [])

    def test_varios_caidos_num_aviso_so(self):
        caido = {"AUPP": False, "loja": False, "livros": False}
        e, _ = passo(VAZIO, caido)
        _, avisos = passo(e, caido)
        self.assertEqual(avisos, ["AUPP, loja e livros fora do ar"])

    def test_o_alvo_que_sai_da_lista_e_esquecido(self):
        caido = {"A": False, "B": True}
        e, _ = passo(VAZIO, caido)
        e, _ = passo(e, caido)
        e, avisos = passo(e, {"B": True})
        self.assertEqual((e, avisos), (VAZIO, []))

    def test_aviso_que_nao_saiu_tenta_de_novo(self):
        caido = {"A": False}
        antes, _ = passo(VAZIO, caido)
        depois, avisos = passo(antes, caido)
        self.assertEqual(avisos, ["A fora do ar"])
        self.assertEqual(passo(guardar(antes, depois, False), caido)[1], ["A fora do ar"])
        self.assertEqual(guardar(antes, depois, True), depois)

    def test_vivo_e_status_abaixo_de_500(self):
        self.assertTrue(vivo(200) and vivo(401) and vivo(404))
        self.assertFalse(vivo(502) or vivo(None))


if __name__ == "__main__":
    unittest.main()
