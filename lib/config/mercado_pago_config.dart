/// Client ID da aplicação Mercado Pago DA PLATAFORMA (uma só, não muda por
/// loja) — aplicação "INARI" no painel do Mercado Pago
/// (developers.mercadopago.com/panel/app/8162106481494061). client_id não
/// é segredo (vai exposto na própria URL de autorização); o client_secret
/// fica só no servidor do site (env var), nunca aqui no app.
const String kMercadoPagoClientId = '8162106481494061';

/// URL base do site (gestor-loja) — usada pra montar o redirect_uri do OAuth
/// (`$kSiteBaseUrl/mp/callback`) e pra chamar as rotas de API dele que só o
/// site sabe fazer (ex: estornar pagamento, que precisa do access_token do
/// Mercado Pago, guardado só lá). Precisa bater exatamente com a URL de
/// redirecionamento cadastrada na aplicação do Mercado Pago.
///
/// 03/12 (INARI): endereço da plataforma (mesmo servidor do site). No app do
/// MP estão cadastrados os dois retornos (este e deliverypetexpress.com.br,
/// que segue valendo pros apps antigos instalados) e o site troca o código
/// usando o endereço por onde o retorno chegou (gestor-loja ba13749).
const String kSiteBaseUrl = 'https://inari.lukz.com.br';
