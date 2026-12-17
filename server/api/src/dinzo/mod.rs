//! A Dinzo, do lado do servidor: o cliente da API, os modelos, o limite de pedidos e as contas sobre o que ela diz.

pub mod api;
pub mod aplicar;
pub mod assinaturas;
pub mod catalogo;
pub mod categorias_dinzo;
pub mod conferencia;
pub mod config;
pub mod copias;
pub mod dinheiro;
pub mod editar;
pub mod impostos;
pub mod limite;
pub mod marcas;
pub mod modelos;
pub mod motor;
pub mod ordens;
pub mod pessoas;
pub mod titulo;

#[cfg(test)]
mod corretora_testes;
#[cfg(test)]
mod motor_testes;
