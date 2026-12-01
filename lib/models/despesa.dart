import 'fornecedor.dart';

class StatusDespesa {
  static const pendente = 'pendente';
  static const pago = 'pago';
  static const cancelado = 'cancelado';
}

const categoriasDespesaSugeridas = [
  'Aluguel',
  'Fornecedores',
  'Salários',
  'Impostos',
  'Imposto do mês (DAS)',
  'Contabilidade',
  'Utilidades',
  'Marketing',
  'Manutenção',
  'Infraestrutura/Tecnologia',
  'Outros',
];

const metodosPagamentoDespesa = ['Dinheiro', 'Pix', 'Transferência', 'Boleto', 'Cartão'];

class Despesa {
  final String? id;
  final Fornecedor? fornecedor;
  final String descricao;
  final String categoria;
  final double valor;
  final DateTime dataVencimento;
  final DateTime? dataPagamento;
  final DateTime? dataCancelamento;
  final String status; // ver StatusDespesa — "atrasado" é derivado, não gravado
  final String? metodoPagamento;
  final String observacoes;
  /// Código de barras/linha digitável do boleto — não vem da NF-e (o XML
  /// não traz isso, só o banco gera depois de registrado), preenchido
  /// manualmente pra facilitar identificar/pagar depois.
  final String? codigoBarrasBoleto;
  /// true só na instância ATUAL/mais recente de uma série recorrente (ex:
  /// mensalidade do iFood) — `gerar_despesas_recorrentes()` (pg_cron diário)
  /// gera a próxima ocorrência automaticamente quando o mês vira, copiando
  /// descrição/categoria/valor, e desliga essa flag na antiga.
  final bool recorrente;
  final int? recorrenciaDia; // dia do mês (1-28) em que a próxima ocorrência nasce

  /// Custo diluído: pagamento anual/semestral entra inteiro no caixa, mas no
  /// custo/lucro cada um dos [diluirMeses] meses de uso leva valor ÷ meses
  /// (`despesa_custo_no_periodo` no banco). null/1 = não diluída.
  final int? diluirMeses;
  final DateTime? diluirInicio;

  Despesa({
    this.id,
    this.fornecedor,
    required this.descricao,
    this.categoria = 'Outros',
    required this.valor,
    required this.dataVencimento,
    this.dataPagamento,
    this.dataCancelamento,
    this.status = StatusDespesa.pendente,
    this.metodoPagamento,
    this.observacoes = '',
    this.codigoBarrasBoleto,
    this.recorrente = false,
    this.recorrenciaDia,
    this.diluirMeses,
    this.diluirInicio,
  });

  bool get diluida => (diluirMeses ?? 1) > 1;
  double get valorMensal => diluida ? valor / diluirMeses! : valor;

  bool get paga => status == StatusDespesa.pago;
  bool get cancelada => status == StatusDespesa.cancelado;
  /// Compara com o início de hoje: vencimento é só data (meia-noite), então
  /// contra `now()` uma conta que vence hoje já contava como atrasada.
  bool get atrasada {
    final agora = DateTime.now();
    return status == StatusDespesa.pendente && dataVencimento.isBefore(DateTime(agora.year, agora.month, agora.day));
  }

  factory Despesa.fromSupabase(Map<String, dynamic> row) {
    final fornecedorRow = row['fornecedor'] as Map<String, dynamic>?;
    return Despesa(
      id: row['id'] as String?,
      fornecedor: fornecedorRow != null ? Fornecedor.fromSupabase(fornecedorRow) : null,
      descricao: row['descricao']?.toString() ?? '',
      categoria: row['categoria']?.toString() ?? 'Outros',
      valor: (row['valor'] as num?)?.toDouble() ?? 0.0,
      dataVencimento: DateTime.parse(row['data_vencimento'].toString()),
      dataPagamento: row['data_pagamento'] != null ? DateTime.parse(row['data_pagamento'].toString()) : null,
      dataCancelamento: row['data_cancelamento'] != null ? DateTime.parse(row['data_cancelamento'].toString()) : null,
      status: row['status']?.toString() ?? StatusDespesa.pendente,
      metodoPagamento: row['metodo_pagamento']?.toString(),
      observacoes: row['observacoes']?.toString() ?? '',
      codigoBarrasBoleto: row['codigo_barras_boleto']?.toString(),
      recorrente: row['recorrente'] as bool? ?? false,
      recorrenciaDia: (row['recorrencia_dia'] as num?)?.toInt(),
      diluirMeses: (row['diluir_meses'] as num?)?.toInt(),
      diluirInicio: row['diluir_inicio'] != null ? DateTime.parse(row['diluir_inicio'].toString()) : null,
    );
  }

  Map<String, dynamic> toSupabaseMap({String? fornecedorId}) {
    return {
      'fornecedor_id': fornecedorId ?? fornecedor?.id,
      'descricao': descricao,
      'categoria': categoria,
      'valor': valor,
      'data_vencimento': dataVencimento.toIso8601String().split('T').first,
      'data_pagamento': dataPagamento?.toIso8601String().split('T').first,
      'data_cancelamento': dataCancelamento?.toIso8601String(),
      'status': status,
      'metodo_pagamento': metodoPagamento,
      'observacoes': observacoes,
      'codigo_barras_boleto': codigoBarrasBoleto,
      'recorrente': recorrente,
      'recorrencia_dia': recorrenciaDia,
      'diluir_meses': diluida ? diluirMeses : null,
      'diluir_inicio': diluida ? (diluirInicio ?? DateTime(dataVencimento.year, dataVencimento.month)).toIso8601String().split('T').first : null,
    };
  }
}
