import 'dart:typed_data';

import 'package:excel/excel.dart';
import 'package:intl/intl.dart';
import 'package:share_plus/share_plus.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../utils/canal_venda_utils.dart';

/// Planilha pro contador: faturamento do mês separado por regime
/// (ICMS-ST × normal, PIS/COFINS monofásico), calculado pelas VENDAS entregues
/// (RPC fiscal_faturamento_regime — mesma regra do emissor de NFC-e).
/// Serve pra meses sem nota e pra conferir contra o resumo das notas.
class FaturamentoRegimeExport {
  static Future<Map<String, dynamic>> carregar(String empresaId, DateTime mes) async {
    final r = await Supabase.instance.client.rpc('fiscal_faturamento_regime', params: {
      'p_empresa': empresaId,
      'p_mes': DateFormat('yyyy-MM-dd').format(DateTime(mes.year, mes.month)),
    });
    return Map<String, dynamic>.from(r as Map);
  }

  static double _n(dynamic v) => (v as num?)?.toDouble() ?? 0;

  /// Gera e abre o compartilhar/salvar. Devolve o resumo usado.
  static Future<Map<String, dynamic>> exportar(String empresaId, DateTime mes) async {
    final d = await carregar(empresaId, mes);
    final rotuloMes = DateFormat('MM/yyyy').format(mes);
    final wb = Excel.createExcel();

    final res = wb['Resumo'];
    wb.delete('Sheet1');
    res.appendRow([TextCellValue('Faturamento $rotuloMes por regime tributário')]);
    res.appendRow([TextCellValue('Pedidos entregues no mês (cancelados fora), calculado pelas vendas')]);
    res.appendRow([]);
    void linha(String t, dynamic v) => res.appendRow([TextCellValue(t), DoubleCellValue(_n(v))]);
    res.appendRow([TextCellValue('Pedidos'), IntCellValue((d['pedidos'] as num?)?.toInt() ?? 0)]);
    linha('Faturamento total', d['total']);
    linha('Mercadorias com ICMS-ST (CSOSN 500)', d['st']);
    linha('Mercadorias sem ST (CSOSN 102)', d['normal']);
    linha('   sem ST e PIS/COFINS monofásico (CST 04)', d['normal_monofasico']);
    linha('   com ST e PIS/COFINS monofásico (CST 04)', d['st_monofasico']);
    linha('Frete cobrado', d['frete']);
    linha('Classificado só pelo NCM (produto sem nota de compra)', d['classificado_por_ncm']);
    res.appendRow([]);
    for (final t in [
      'Valor de cada pedido já com desconto; o valor sem frete é rateado entre os itens pelo preço.',
      'Regime: CST/CSOSN da última nota de compra; sem nota, ração/petisco (NCM 2309.10, 2309.90.10, 2309.90.30) = ST, resto = normal.',
      'Monofásico: NCM 3003, 3004, 3303–3307, 3401.11, 3401.20, 9603.21.',
      'Diferenças de centavos entre abas = arredondamento do rateio.',
    ]) {
      res.appendRow([TextCellValue(t)]);
    }

    final can = wb['Por canal'];
    can.appendRow(['Canal', 'Pedidos', 'Com ST', 'Sem ST', 'dos quais monofásico', 'Frete', 'Total'].map((e) => TextCellValue(e)).toList());
    for (final c in (d['canais'] as List? ?? const [])) {
      can.appendRow([
        TextCellValue(rotuloCanalVenda('${c['canal']}')),
        IntCellValue((c['pedidos'] as num?)?.toInt() ?? 0),
        DoubleCellValue(_n(c['st'])),
        DoubleCellValue(_n(c['normal'])),
        DoubleCellValue(_n(c['monofasico'])),
        DoubleCellValue(_n(c['frete'])),
        DoubleCellValue(_n(c['total'])),
      ]);
    }

    final it = wb['Itens'];
    it.appendRow(['Data', 'Pedido', 'Canal', 'Produto', 'NCM', 'CSOSN', 'CFOP', 'CST PIS/COFINS', 'Regime ICMS', 'Monofásico', 'Origem', 'Qtd', 'Valor']
        .map((e) => TextCellValue(e))
        .toList());
    for (final i in (d['itens'] as List? ?? const [])) {
      it.appendRow([
        TextCellValue('${i['data'] ?? ''}'),
        IntCellValue((i['pedido'] as num?)?.toInt() ?? 0),
        TextCellValue(rotuloCanalVenda('${i['canal']}')),
        TextCellValue('${i['produto'] ?? ''}'),
        TextCellValue('${i['ncm'] ?? ''}'),
        TextCellValue('${i['csosn'] ?? ''}'),
        TextCellValue('${i['cfop'] ?? ''}'),
        TextCellValue('${i['pis_cst'] ?? ''}'),
        TextCellValue('${i['regime'] ?? ''}'),
        TextCellValue(i['monofasico'] == true ? 'Sim' : 'Não'),
        TextCellValue('${i['fonte'] ?? ''}'),
        DoubleCellValue(_n(i['quantidade'])),
        DoubleCellValue(_n(i['valor'])),
      ]);
    }

    final bytes = wb.encode();
    if (bytes == null) throw Exception('Falha ao gerar a planilha.');
    await Share.shareXFiles(
      [
        XFile.fromData(
          Uint8List.fromList(bytes),
          name: 'faturamento_regime_${DateFormat('yyyy-MM').format(mes)}.xlsx',
          mimeType: 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
        ),
      ],
      text: 'Faturamento $rotuloMes — ST × normal',
    );
    return d;
  }
}
