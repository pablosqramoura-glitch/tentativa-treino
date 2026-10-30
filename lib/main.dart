import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_generative_ai/google_generative_ai.dart';
import 'package:http/http.dart' as http;
import 'package:image_picker/image_picker.dart';
import 'package:shared_preferences/shared_preferences.dart';

String novoId() => DateTime.now().microsecondsSinceEpoch.toString();

int paraInt(dynamic v, int padrao) {
  if (v is num) return v.toInt();
  if (v is String) return int.tryParse(v.trim()) ?? padrao;
  return padrao;
}

double paraDouble(dynamic v, double padrao) {
  if (v is num) return v.toDouble();
  if (v is String) {
    return double.tryParse(v.trim().replaceAll(',', '.')) ?? padrao;
  }
  return padrao;
}

String fmtCarga(double c) => c % 1 == 0 ? '${c.toInt()}' : c.toStringAsFixed(1);

String fmtData(String? iso) {
  if (iso == null) return '';
  final d = DateTime.tryParse(iso);
  if (d == null) return '';
  final l = d.toLocal();
  String dois(int n) => n.toString().padLeft(2, '0');
  return '${dois(l.day)}/${dois(l.month)}/${l.year} ${dois(l.hour)}:${dois(l.minute)}';
}

class Exercicio {
  String nome;
  int series;
  String repeticoes;
  int descanso;
  double carga;

  Exercicio({
    required this.nome,
    this.series = 3,
    this.repeticoes = '10-12',
    this.descanso = 60,
    this.carga = 0,
  });

  factory Exercicio.fromJson(Map<String, dynamic> j) => Exercicio(
        nome: '${j['nome'] ?? 'Exercício'}',
        series: paraInt(j['series'], 3).clamp(1, 20).toInt(),
        repeticoes: '${j['repeticoes'] ?? '10'}',
        descanso: paraInt(j['descanso'], 60).clamp(0, 600).toInt(),
        carga: paraDouble(j['carga'], 0),
      );

  Map<String, dynamic> toJson() => {
        'nome': nome,
        'series': series,
        'repeticoes': repeticoes,
        'descanso': descanso,
        'carga': carga,
      };
}

class Treino {
  String id;
  String dia;
  List<String> grupos;
  List<Exercicio> exercicios;
  String? ultimoTreino;

  Treino({
    required this.id,
    required this.dia,
    required this.grupos,
    required this.exercicios,
    this.ultimoTreino,
  });

  factory Treino.fromJson(Map<String, dynamic> j) {
    final grupos = <String>[];
    final g = j['gruposMusculares'];
    if (g is List) {
      for (final item in g) {
        grupos.add('$item');
      }
    }
    final exercicios = <Exercicio>[];
    final e = j['exercicios'];
    if (e is List) {
      for (final item in e) {
        exercicios.add(Exercicio.fromJson(Map<String, dynamic>.from(item as Map)));
      }
    }
    return Treino(
      id: j['id']?.toString() ?? novoId(),
      dia: '${j['dia'] ?? 'Treino'}',
      grupos: grupos,
      exercicios: exercicios,
      ultimoTreino: j['ultimoTreino']?.toString(),
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'dia': dia,
        'gruposMusculares': grupos,
        'exercicios': exercicios.map((e) => e.toJson()).toList(),
        'ultimoTreino': ultimoTreino,
      };
}

class SessaoItem {
  final String nome;
  final double carga;
  final int series;

  SessaoItem({required this.nome, required this.carga, required this.series});

  factory SessaoItem.fromJson(Map<String, dynamic> j) => SessaoItem(
        nome: '${j['nome'] ?? ''}',
        carga: paraDouble(j['carga'], 0),
        series: paraInt(j['series'], 0),
      );

  Map<String, dynamic> toJson() => {'nome': nome, 'carga': carga, 'series': series};
}

class Sessao {
  final String id;
  final String data;
  final String treinoId;
  final String treinoNome;
  final List<SessaoItem> itens;

  Sessao({
    required this.id,
    required this.data,
    required this.treinoId,
    required this.treinoNome,
    required this.itens,
  });

  factory Sessao.fromJson(Map<String, dynamic> j) {
    final itens = <SessaoItem>[];
    final l = j['itens'];
    if (l is List) {
      for (final item in l) {
        itens.add(SessaoItem.fromJson(Map<String, dynamic>.from(item as Map)));
      }
    }
    return Sessao(
      id: j['id']?.toString() ?? novoId(),
      data: '${j['data'] ?? ''}',
      treinoId: '${j['treinoId'] ?? ''}',
      treinoNome: '${j['treinoNome'] ?? ''}',
      itens: itens,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'data': data,
        'treinoId': treinoId,
        'treinoNome': treinoNome,
        'itens': itens.map((i) => i.toJson()).toList(),
      };
}

class Sugestao {
  final String nome;
  final int? series;
  final String? repeticoes;
  final double? carga;
  final String motivo;

  Sugestao({
    required this.nome,
    this.series,
    this.repeticoes,
    this.carga,
    this.motivo = '',
  });

  factory Sugestao.fromJson(Map<String, dynamic> j) => Sugestao(
        nome: '${j['nome'] ?? ''}',
        series: j['series'] == null ? null : paraInt(j['series'], 3),
        repeticoes: j['repeticoes']?.toString(),
        carga: j['carga'] == null ? null : paraDouble(j['carga'], 0),
        motivo: '${j['motivo'] ?? ''}',
      );
}

/// Aviso amigável vindo da camada de IA (mostrado direto ao usuário).
class IaAviso implements Exception {
  final String mensagem;
  IaAviso(this.mensagem);

  @override
  String toString() => mensagem;
}

const String kModeloPadrao = 'gemini-2.5-flash';
const String kGroqModeloPadrao = 'qwen/qwen3.6-27b';

class AppState extends ChangeNotifier {
  List<Treino> treinos = [];
  List<Sessao> historico = [];

  /// 'groq' ou 'gemini'
  String provedor = 'groq';

  String apiKey = ''; // chave do Gemini
  String modelo = kModeloPadrao; // modelo do Gemini
  String groqKey = '';
  String groqModelo = kGroqModeloPadrao;

  String get chaveAtiva => provedor == 'groq' ? groqKey : apiKey;
  String get nomeProvedor => provedor == 'groq' ? 'Groq' : 'Gemini';

  Future<void> carregar() async {
    final p = await SharedPreferences.getInstance();
    provedor = p.getString('provedor') ?? 'groq';
    apiKey = p.getString('geminiKey') ?? '';
    modelo = p.getString('modelo') ?? kModeloPadrao;
    groqKey = p.getString('groqKey') ?? '';
    groqModelo = p.getString('groqModelo') ?? kGroqModeloPadrao;
    try {
      final t = p.getString('treinos_v2');
      if (t != null) {
        treinos = (jsonDecode(t) as List)
            .map((e) => Treino.fromJson(Map<String, dynamic>.from(e as Map)))
            .toList();
      }
      final h = p.getString('historico_v2');
      if (h != null) {
        historico = (jsonDecode(h) as List)
            .map((e) => Sessao.fromJson(Map<String, dynamic>.from(e as Map)))
            .toList();
      }
    } catch (_) {
      // dados corrompidos: começa vazio
    }
    notifyListeners();
  }

  Future<void> salvar() async {
    final p = await SharedPreferences.getInstance();
    await p.setString(
        'treinos_v2', jsonEncode(treinos.map((t) => t.toJson()).toList()));
    await p.setString(
        'historico_v2', jsonEncode(historico.map((s) => s.toJson()).toList()));
    notifyListeners();
  }

  Future<void> salvarConfig({
    required String novoProvedor,
    required String chaveGemini,
    required String modeloGemini,
    required String chaveGroq,
    required String modeloGroq,
  }) async {
    final p = await SharedPreferences.getInstance();
    provedor = novoProvedor;
    apiKey = chaveGemini;
    modelo = modeloGemini.isEmpty ? kModeloPadrao : modeloGemini;
    groqKey = chaveGroq;
    groqModelo = modeloGroq.isEmpty ? kGroqModeloPadrao : modeloGroq;
    await p.setString('provedor', provedor);
    await p.setString('geminiKey', apiKey);
    await p.setString('modelo', modelo);
    await p.setString('groqKey', groqKey);
    await p.setString('groqModelo', groqModelo);
    notifyListeners();
  }

  /// Última carga registrada no histórico para um exercício (pelo nome).
  double? ultimaCarga(String nome) {
    final alvo = nome.toLowerCase().trim();
    for (var i = historico.length - 1; i >= 0; i--) {
      for (final item in historico[i].itens) {
        if (item.nome.toLowerCase().trim() == alvo) return item.carga;
      }
    }
    return null;
  }

  String exportar() => jsonEncode({
        'versao': 2,
        'treinos': treinos.map((t) => t.toJson()).toList(),
        'historico': historico.map((s) => s.toJson()).toList(),
      });

  Future<void> importar(String texto) async {
    final m = jsonDecode(texto) as Map;
    final novosTreinos = (m['treinos'] as List)
        .map((e) => Treino.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList();
    final novoHistorico = ((m['historico'] as List?) ?? [])
        .map((e) => Sessao.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList();
    treinos = novosTreinos;
    historico = novoHistorico;
    await salvar();
  }
}

final AppState appState = AppState();

class IaService {
  static const String _promptPlanilha = '''
Analise o arquivo de treino fornecido (foto ou PDF de uma planilha de academia).
Responda SOMENTE com um JSON (lista), sem texto extra, neste formato:
[{
  "dia": "Treino A",
  "gruposMusculares": ["Peito", "Tríceps"],
  "exercicios": [
    {"nome": "Supino Reto", "series": 4, "repeticoes": "10-12", "descanso": 90, "carga": 0}
  ]
}]
Regras: "descanso" em segundos (use 60 se não constar), "carga" em kg (use 0 se não constar),
"series" é um número inteiro e "repeticoes" é texto. Escreva tudo em português.
Se houver vários dias de treino (A, B, C...), devolva um item da lista para cada um.
''';

  // ---------- utilitários ----------

  /// Remove blocos de raciocínio, cercas de código e texto fora do JSON.
  static String _extrairJson(String bruto) {
    var t = bruto.replaceAll(RegExp(r'<think>[\s\S]*?</think>'), '');
    t = t.replaceAll('```json', '').replaceAll('```', '').trim();
    final ini = t.indexOf(RegExp(r'[\[{]'));
    final fimA = t.lastIndexOf(']');
    final fimB = t.lastIndexOf('}');
    final fim = fimA > fimB ? fimA : fimB;
    if (ini >= 0 && fim > ini) return t.substring(ini, fim + 1);
    return t;
  }

  static bool _temporario(Object e) {
    final s = e.toString().toLowerCase();
    return s.contains('503') ||
        s.contains('unavailable') ||
        s.contains('high demand') ||
        s.contains('overloaded') ||
        s.contains('over capacity');
  }

  /// Tenta até 3 vezes quando o servidor da IA está sobrecarregado.
  static Future<String> _comRetentativa(Future<String> Function() fn) async {
    var tentativa = 0;
    while (true) {
      try {
        return await fn();
      } catch (e) {
        tentativa++;
        if (e is IaAviso || !_temporario(e) || tentativa >= 3) rethrow;
        await Future.delayed(Duration(seconds: tentativa * 3));
      }
    }
  }

  // ---------- provedores ----------

  static Future<String> _gerarGemini(
      String prompt, Uint8List? bytes, String? mime) async {
    final model = GenerativeModel(
      model: appState.modelo,
      apiKey: appState.apiKey,
      generationConfig: GenerationConfig(responseMimeType: 'application/json'),
    );
    final partes = <Part>[TextPart(prompt)];
    if (bytes != null && mime != null) {
      partes.add(DataPart(mime, bytes));
    }
    final resp = await model.generateContent([Content.multi(partes)]);
    return resp.text ?? '';
  }

  static Future<String> _gerarGroq(
      String prompt, Uint8List? bytes, String? mime) async {
    final conteudo = <Map<String, dynamic>>[
      {'type': 'text', 'text': prompt},
    ];
    if (bytes != null && mime != null) {
      if (mime == 'application/pdf') {
        throw IaAviso(
            'A Groq lê só imagens (foto, JPG ou PNG). Para PDF, tire um print da planilha ou troque para o Gemini nas configurações.');
      }
      final b64 = base64Encode(bytes);
      if (b64.length > 4000000) {
        throw IaAviso(
            'Imagem grande demais para a Groq (limite de cerca de 4 MB). Tire a foto de novo ou use uma imagem menor.');
      }
      conteudo.add({
        'type': 'image_url',
        'image_url': {'url': 'data:$mime;base64,$b64'},
      });
    }

    final resp = await http
        .post(
          Uri.parse('https://api.groq.com/openai/v1/chat/completions'),
          headers: {
            'Content-Type': 'application/json',
            'Authorization': 'Bearer ${appState.groqKey}',
          },
          body: jsonEncode({
            'model': appState.groqModelo,
            'messages': [
              {'role': 'user', 'content': conteudo},
            ],
            'temperature': 0.2,
            'max_completion_tokens': 8192,
          }),
        )
        .timeout(const Duration(seconds: 120));

    final corpo = utf8.decode(resp.bodyBytes);
    if (resp.statusCode != 200) {
      throw Exception('Groq ${resp.statusCode}: $corpo');
    }
    final data = jsonDecode(corpo);
    final msg = data['choices'][0]['message'];
    return (msg['content'] ?? '').toString();
  }

  static Future<String> _gerar(String prompt,
      {Uint8List? bytes, String? mime}) {
    return _comRetentativa(() {
      if (appState.provedor == 'groq') {
        return _gerarGroq(prompt, bytes, mime);
      }
      return _gerarGemini(prompt, bytes, mime);
    });
  }

  // ---------- funções do app ----------

  static Future<List<Treino>> lerPlanilha(Uint8List bytes, String mime) async {
    final bruto = await _gerar(_promptPlanilha, bytes: bytes, mime: mime);
    final texto = _extrairJson(bruto);
    if (texto.trim().isEmpty) {
      throw IaAviso('A IA não devolveu resposta. Tente de novo.');
    }
    final decoded = jsonDecode(texto);
    List<dynamic> lista;
    if (decoded is List) {
      lista = decoded;
    } else if (decoded is Map && decoded['treinos'] is List) {
      lista = decoded['treinos'] as List;
    } else {
      lista = [decoded];
    }
    return lista
        .map<Treino>(
            (e) => Treino.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList();
  }

  static Future<List<Sugestao>> sugerir(Treino t) async {
    final recentes = appState.historico.where((s) => s.treinoId == t.id).toList();
    final ultimos =
        recentes.length > 5 ? recentes.sublist(recentes.length - 5) : recentes;

    final prompt = '''
Você é um personal trainer experiente. Treino atual (JSON):
${jsonEncode(t.toJson())}

Últimas sessões registradas deste treino (JSON, pode estar vazio):
${jsonEncode(ultimos.map((s) => s.toJson()).toList())}

Sugira a progressão para a próxima sessão. Aumente a carga com cautela, em pequenos incrementos,
quando o histórico indicar que o treino está sendo completado; mantenha se não houver histórico.
Responda SOMENTE com JSON (lista), um item por exercício que deve mudar:
[{"nome": "nome EXATO do exercício", "series": 4, "repeticoes": "8-10", "carga": 32.5, "motivo": "frase curta"}]
Escreva em português.
''';

    final texto = _extrairJson(await _gerar(prompt));
    if (texto.trim().isEmpty) {
      throw IaAviso('A IA não devolveu resposta. Tente de novo.');
    }
    final decoded = jsonDecode(texto);
    final lista = decoded is List ? decoded : [decoded];
    return lista
        .map<Sugestao>(
            (e) => Sugestao.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList();
  }
}

const Color kFundoCard = Color(0xFF1E1E1E);

void aviso(BuildContext context, String texto) {
  if (!context.mounted) return;
  ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(texto)));
}

String mensagemErro(Object e) {
  if (e is IaAviso) return e.mensagem;
  if (e is TimeoutException) {
    return 'A IA demorou demais para responder. Tente de novo.';
  }
  if (e is FormatException) {
    return 'A IA devolveu um formato inesperado. Tente de novo com uma imagem mais nítida.';
  }
  final t = e.toString();
  final baixo = t.toLowerCase();
  if (e is SocketException ||
      baixo.contains('socketexception') ||
      baixo.contains('failed host lookup') ||
      baixo.contains('clientexception')) {
    return 'Sem conexão com a internet.';
  }
  if (baixo.contains('503') ||
      baixo.contains('unavailable') ||
      baixo.contains('high demand') ||
      baixo.contains('overloaded') ||
      baixo.contains('over capacity')) {
    return 'O servidor da IA está sobrecarregado. Tentei algumas vezes; espere alguns minutos e tente de novo.';
  }
  if (baixo.contains('api key') ||
      baixo.contains('api_key') ||
      baixo.contains('invalid_api_key') ||
      baixo.contains('permission_denied') ||
      baixo.contains('401') ||
      baixo.contains('403')) {
    return 'Chave da IA inválida ou sem permissão. Confira em Configurações.';
  }
  if (baixo.contains('413') || baixo.contains('too large')) {
    return 'Imagem grande demais. Tire a foto de novo ou use uma imagem menor.';
  }
  if (baixo.contains('quota') ||
      baixo.contains('429') ||
      baixo.contains('resource_exhausted') ||
      baixo.contains('rate limit')) {
    return 'Limite da API atingido. Tente de novo daqui a pouco.';
  }
  if (baixo.contains('not found') ||
      baixo.contains('404') ||
      baixo.contains('does not exist') ||
      baixo.contains('decommissioned') ||
      baixo.contains('no longer available')) {
    return 'Modelo indisponível. Troque o nome do modelo em Configurações.';
  }
  return 'Erro: $t';
}

Future<bool> garantirChave(BuildContext context) async {
  if (appState.chaveAtiva.isNotEmpty) return true;
  final ir = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      backgroundColor: kFundoCard,
      title: Text('Chave da ${appState.nomeProvedor} necessária'),
      content: Text(
          'Para usar a IA, cadastre sua chave da ${appState.nomeProvedor} nas configurações.'),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: const Text('Cancelar', style: TextStyle(color: Colors.white54)),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context, true),
          child: const Text('Abrir configurações'),
        ),
      ],
    ),
  );
  if (ir == true && context.mounted) {
    await Navigator.push(
        context, MaterialPageRoute(builder: (_) => const ConfigScreen()));
  }
  return appState.chaveAtiva.isNotEmpty;
}

Future<bool> confirmar(BuildContext context, String titulo, String texto) async {
  final r = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      backgroundColor: kFundoCard,
      title: Text(titulo),
      content: Text(texto),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: const Text('Cancelar', style: TextStyle(color: Colors.white54)),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context, true),
          child: const Text('Confirmar'),
        ),
      ],
    ),
  );
  return r == true;
}

Future<String?> pedirTexto(
  BuildContext context, {
  required String titulo,
  String inicial = '',
  String? dica,
  int linhas = 1,
}) async {
  final controller = TextEditingController(text: inicial);
  final r = await showDialog<String>(
    context: context,
    builder: (context) => AlertDialog(
      backgroundColor: kFundoCard,
      title: Text(titulo),
      content: TextField(
        controller: controller,
        autofocus: true,
        maxLines: linhas,
        decoration: InputDecoration(hintText: dica),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancelar', style: TextStyle(color: Colors.white54)),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context, controller.text.trim()),
          child: const Text('OK'),
        ),
      ],
    ),
  );
  return r;
}

class ConfigScreen extends StatefulWidget {
  const ConfigScreen({super.key});

  @override
  State<ConfigScreen> createState() => _ConfigScreenState();
}

class _ConfigScreenState extends State<ConfigScreen> {
  late final TextEditingController _chaveGroq;
  late final TextEditingController _modeloGroq;
  late final TextEditingController _chaveGemini;
  late final TextEditingController _modeloGemini;
  late String _provedor;
  bool _ocultar = true;

  @override
  void initState() {
    super.initState();
    _provedor = appState.provedor;
    _chaveGroq = TextEditingController(text: appState.groqKey);
    _modeloGroq = TextEditingController(text: appState.groqModelo);
    _chaveGemini = TextEditingController(text: appState.apiKey);
    _modeloGemini = TextEditingController(text: appState.modelo);
  }

  @override
  void dispose() {
    _chaveGroq.dispose();
    _modeloGroq.dispose();
    _chaveGemini.dispose();
    _modeloGemini.dispose();
    super.dispose();
  }

  Future<void> _salvar() async {
    await appState.salvarConfig(
      novoProvedor: _provedor,
      chaveGemini: _chaveGemini.text.trim(),
      modeloGemini: _modeloGemini.text.trim(),
      chaveGroq: _chaveGroq.text.trim(),
      modeloGroq: _modeloGroq.text.trim(),
    );
    if (!mounted) return;
    if (_provedor == 'groq' && _chaveGroq.text.trim().startsWith('xai-')) {
      aviso(context,
          'Salvo, mas essa chave parece ser do Grok (xAI), que é outro serviço. A Groq (groq.com) usa chaves que começam com gsk_.');
    } else {
      aviso(context, 'Configurações salvas.');
    }
  }

  Future<void> _copiarBackup() async {
    await Clipboard.setData(ClipboardData(text: appState.exportar()));
    if (mounted) {
      aviso(context,
          'Backup copiado! Cole em um bloco de notas ou mande para você mesmo.');
    }
  }

  Future<void> _restaurarBackup() async {
    final texto = await pedirTexto(
      context,
      titulo: 'Colar backup',
      dica: 'Cole aqui o texto do backup',
      linhas: 6,
    );
    if (texto == null || texto.isEmpty || !mounted) return;
    final ok = await confirmar(context, 'Restaurar backup',
        'Isso substitui seus treinos e histórico atuais.');
    if (!ok) return;
    try {
      await appState.importar(texto);
      if (mounted) aviso(context, 'Backup restaurado!');
    } catch (e) {
      if (mounted) aviso(context, 'Backup inválido.');
    }
  }

  InputDecoration _campoChave(String rotulo) => InputDecoration(
        labelText: rotulo,
        suffixIcon: IconButton(
          icon: Icon(_ocultar ? Icons.visibility : Icons.visibility_off),
          onPressed: () => setState(() => _ocultar = !_ocultar),
        ),
      );

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Configurações')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const Text('IA',
              style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.bold,
                  color: Colors.cyanAccent)),
          const SizedBox(height: 12),
          SegmentedButton<String>(
            segments: const [
              ButtonSegment(value: 'groq', label: Text('Groq')),
              ButtonSegment(value: 'gemini', label: Text('Gemini')),
            ],
            selected: {_provedor},
            onSelectionChanged: (s) => setState(() => _provedor = s.first),
          ),
          const SizedBox(height: 16),
          if (_provedor == 'groq') ...[
            const Text(
              'Chave gratuita em console.groq.com/keys (começa com gsk_). A Groq lê só imagens: foto ou JPG/PNG, não PDF.',
              style: TextStyle(color: Colors.white54),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _chaveGroq,
              obscureText: _ocultar,
              decoration: _campoChave('Chave da Groq'),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _modeloGroq,
              decoration: const InputDecoration(
                labelText: 'Modelo (com suporte a imagem)',
                helperText:
                    'Se der erro de modelo, veja a lista atual em console.groq.com/docs/models.',
                helperMaxLines: 2,
              ),
            ),
          ] else ...[
            const Text(
              'Chave gratuita no Google AI Studio (aistudio.google.com). Lê foto e PDF.',
              style: TextStyle(color: Colors.white54),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _chaveGemini,
              obscureText: _ocultar,
              decoration: _campoChave('Chave do Gemini'),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _modeloGemini,
              decoration: const InputDecoration(
                labelText: 'Modelo',
                helperText:
                    'Se o Google aposentar este modelo, troque o nome aqui.',
                helperMaxLines: 2,
              ),
            ),
          ],
          const SizedBox(height: 16),
          FilledButton(onPressed: _salvar, child: const Text('Salvar')),
          const SizedBox(height: 32),
          const Text('Backup',
              style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.bold,
                  color: Colors.cyanAccent)),
          const SizedBox(height: 4),
          const Text(
            'Seus dados ficam só neste aparelho. Guarde um backup para não perder ao trocar de celular.',
            style: TextStyle(color: Colors.white54),
          ),
          const SizedBox(height: 12),
          OutlinedButton.icon(
            onPressed: _copiarBackup,
            icon: const Icon(Icons.copy),
            label: const Text('Copiar backup'),
          ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            onPressed: _restaurarBackup,
            icon: const Icon(Icons.paste),
            label: const Text('Restaurar backup'),
          ),
        ],
      ),
    );
  }
}

class HistoricoScreen extends StatelessWidget {
  const HistoricoScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: appState,
      builder: (context, _) {
        final sessoes = appState.historico.reversed.toList();
        return Scaffold(
          appBar: AppBar(title: const Text('Histórico')),
          body: sessoes.isEmpty
              ? const Center(
                  child: Padding(
                    padding: EdgeInsets.all(24),
                    child: Text(
                      'Nenhum treino registrado ainda.\nFinalize um treino para ele aparecer aqui.',
                      textAlign: TextAlign.center,
                    ),
                  ),
                )
              : ListView.builder(
                  padding: const EdgeInsets.all(12),
                  itemCount: sessoes.length,
                  itemBuilder: (context, i) {
                    final s = sessoes[i];
                    return Card(
                      color: Theme.of(context).colorScheme.surface,
                      clipBehavior: Clip.antiAlias,
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(16)),
                      child: ExpansionTile(
                        title: Text(s.treinoNome,
                            style: const TextStyle(fontWeight: FontWeight.bold)),
                        subtitle: Text(fmtData(s.data)),
                        children: s.itens
                            .map<Widget>((it) => ListTile(
                                  dense: true,
                                  title: Text(it.nome),
                                  trailing: Text(
                                      '${it.series} séries • ${fmtCarga(it.carga)} kg'),
                                ))
                            .toList(),
                      ),
                    );
                  },
                ),
        );
      },
    );
  }
}

class TreinoScreen extends StatefulWidget {
  final String treinoId;
  const TreinoScreen({super.key, required this.treinoId});

  @override
  State<TreinoScreen> createState() => _TreinoScreenState();
}

class _TreinoScreenState extends State<TreinoScreen> {
  final Map<Exercicio, int> _feitas = {};
  Timer? _timer;
  int _total = 0;
  int _restante = 0;
  String _nomeDescanso = '';
  bool _carregando = false;

  Treino? get _treino {
    for (final t in appState.treinos) {
      if (t.id == widget.treinoId) return t;
    }
    return null;
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  // ---------- Descanso ----------

  void _iniciarDescanso(int segundos, String nome) {
    _timer?.cancel();
    if (segundos <= 0) {
      setState(() {
        _total = 0;
        _restante = 0;
      });
      return;
    }
    setState(() {
      _total = segundos;
      _restante = segundos;
      _nomeDescanso = nome;
    });
    _timer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) {
        t.cancel();
        return;
      }
      if (_restante <= 1) {
        t.cancel();
        HapticFeedback.heavyImpact();
        setState(() => _restante = 0);
      } else {
        setState(() => _restante--);
      }
    });
  }

  void _fecharDescanso() {
    _timer?.cancel();
    if (!mounted) return;
    setState(() {
      _total = 0;
      _restante = 0;
    });
  }

  Widget _barraDescanso() {
    final acabou = _restante == 0;
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
      decoration: const BoxDecoration(
        color: kFundoCard,
        border: Border(top: BorderSide(color: Colors.cyanAccent, width: 2)),
      ),
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('Descanso • $_nomeDescanso',
                style: const TextStyle(color: Colors.white54)),
            Text(
              acabou ? 'Bora!' : '$_restante s',
              style: const TextStyle(
                  fontSize: 40,
                  fontWeight: FontWeight.bold,
                  color: Colors.cyanAccent),
            ),
            const SizedBox(height: 8),
            LinearProgressIndicator(
              value: _total == 0 ? 0 : _restante / _total,
              color: Colors.blueAccent,
            ),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                TextButton(
                  onPressed: () => _iniciarDescanso(_restante + 15, _nomeDescanso),
                  child: const Text('+15s'),
                ),
                TextButton(
                  onPressed: _fecharDescanso,
                  child: Text(acabou ? 'Fechar' : 'Pular',
                      style: const TextStyle(color: Colors.white54)),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  // ---------- Séries ----------

  void _marcarSerie(Exercicio ex, int i) {
    final atual = _feitas[ex] ?? 0;
    if (i < atual) {
      setState(() => _feitas[ex] = i);
    } else {
      setState(() => _feitas[ex] = i + 1);
      _iniciarDescanso(ex.descanso, ex.nome);
    }
  }

  Widget _bolinha(int i, bool feita, VoidCallback onTap) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: 42,
        height: 42,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: feita ? Colors.cyanAccent : Colors.transparent,
          border: Border.all(
              color: feita ? Colors.cyanAccent : Colors.white38, width: 2),
        ),
        child: feita
            ? const Icon(Icons.check, color: Colors.black, size: 22)
            : Text('${i + 1}',
                style: const TextStyle(
                    color: Colors.white70, fontWeight: FontWeight.bold)),
      ),
    );
  }

  // ---------- Edição ----------

  Future<void> _editarCarga(Exercicio ex) async {
    final texto = await pedirTexto(
      context,
      titulo: ex.nome,
      inicial: fmtCarga(ex.carga),
      dica: 'Carga em kg',
    );
    if (texto == null) return;
    final v = double.tryParse(texto.replaceAll(',', '.'));
    if (v == null) return;
    ex.carga = v;
    await appState.salvar();
  }

  Future<void> _editarExercicio(Treino t, {Exercicio? ex}) async {
    final nome = TextEditingController(text: ex?.nome ?? '');
    final series = TextEditingController(text: '${ex?.series ?? 3}');
    final reps = TextEditingController(text: ex?.repeticoes ?? '10-12');
    final descanso = TextEditingController(text: '${ex?.descanso ?? 60}');
    final carga =
        TextEditingController(text: ex == null ? '0' : fmtCarga(ex.carga));

    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: kFundoCard,
        title: Text(ex == null ? 'Novo exercício' : 'Editar exercício'),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: nome,
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(labelText: 'Nome'),
            ),
            TextField(
              controller: series,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(labelText: 'Séries'),
            ),
            TextField(
              controller: reps,
              decoration: const InputDecoration(labelText: 'Repetições'),
            ),
            TextField(
              controller: descanso,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(labelText: 'Descanso (segundos)'),
            ),
            TextField(
              controller: carga,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: const InputDecoration(labelText: 'Carga (kg)'),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancelar', style: TextStyle(color: Colors.white54)),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Salvar'),
          ),
        ],
      ),
    );

    if (ok != true || nome.text.trim().isEmpty) return;

    final s = paraInt(series.text, 3).clamp(1, 20).toInt();
    final d = paraInt(descanso.text, 60).clamp(0, 600).toInt();
    final c = paraDouble(carga.text, 0);
    final r = reps.text.trim().isEmpty ? '10' : reps.text.trim();

    if (ex == null) {
      t.exercicios.add(Exercicio(
        nome: nome.text.trim(),
        series: s,
        repeticoes: r,
        descanso: d,
        carga: c,
      ));
    } else {
      ex.nome = nome.text.trim();
      ex.series = s;
      ex.repeticoes = r;
      ex.descanso = d;
      ex.carga = c;
    }
    await appState.salvar();
  }

  Future<void> _removerExercicio(Treino t, Exercicio ex) async {
    final ok = await confirmar(context, 'Remover exercício', 'Remover "${ex.nome}"?');
    if (!ok) return;
    t.exercicios.remove(ex);
    _feitas.remove(ex);
    await appState.salvar();
  }

  // ---------- Finalizar ----------

  Future<void> _finalizar(Treino t) async {
    final itens = <SessaoItem>[];
    for (final ex in t.exercicios) {
      final f = _feitas[ex] ?? 0;
      if (f > 0) {
        itens.add(SessaoItem(nome: ex.nome, carga: ex.carga, series: f));
      }
    }
    if (itens.isEmpty) {
      aviso(context, 'Marque ao menos uma série para registrar.');
      return;
    }
    final agora = DateTime.now().toIso8601String();
    appState.historico.add(Sessao(
      id: novoId(),
      data: agora,
      treinoId: t.id,
      treinoNome: t.dia,
      itens: itens,
    ));
    t.ultimoTreino = agora;
    _feitas.clear();
    _fecharDescanso();
    await appState.salvar();
    if (mounted) aviso(context, 'Treino registrado no histórico!');
  }

  // ---------- IA ----------

  Future<void> _sugerir(Treino t) async {
    if (t.exercicios.isEmpty) {
      aviso(context, 'Adicione exercícios primeiro.');
      return;
    }
    if (!await garantirChave(context)) return;
    if (!mounted) return;

    setState(() => _carregando = true);
    List<Sugestao> sugestoes = [];
    try {
      sugestoes = await IaService.sugerir(t);
    } catch (e) {
      if (mounted) aviso(context, mensagemErro(e));
    } finally {
      if (mounted) setState(() => _carregando = false);
    }
    if (sugestoes.isEmpty || !mounted) return;

    final aplicar = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: kFundoCard,
        title: const Text('Sugestões da IA'),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: sugestoes.map<Widget>((s) {
            final partes = <String>[];
            if (s.series != null) partes.add('${s.series} séries');
            if (s.repeticoes != null) partes.add('${s.repeticoes} reps');
            if (s.carga != null) partes.add('${fmtCarga(s.carga!)} kg');
            return Padding(
              padding: const EdgeInsets.only(bottom: 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(s.nome, style: const TextStyle(fontWeight: FontWeight.bold)),
                  if (partes.isNotEmpty)
                    Text(partes.join(' • '),
                        style: const TextStyle(color: Colors.cyanAccent)),
                  if (s.motivo.isNotEmpty)
                    Text(s.motivo, style: const TextStyle(color: Colors.white60)),
                ],
              ),
            );
          }).toList(),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Fechar', style: TextStyle(color: Colors.white54)),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Aplicar tudo'),
          ),
        ],
      ),
    );
    if (aplicar != true) return;

    for (final s in sugestoes) {
      for (final ex in t.exercicios) {
        if (ex.nome.toLowerCase().trim() == s.nome.toLowerCase().trim()) {
          if (s.series != null) ex.series = s.series!.clamp(1, 20).toInt();
          if (s.repeticoes != null && s.repeticoes!.isNotEmpty) {
            ex.repeticoes = s.repeticoes!;
          }
          if (s.carga != null) ex.carga = s.carga!;
        }
      }
    }
    await appState.salvar();
    if (mounted) aviso(context, 'Sugestões aplicadas!');
  }

  // ---------- Interface ----------

  Widget _cartaoExercicio(Treino t, Exercicio ex) {
    final feitas = _feitas[ex] ?? 0;
    final ultima = appState.ultimaCarga(ex.nome);
    return Card(
      color: Theme.of(context).colorScheme.surface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(ex.nome,
                          style: const TextStyle(
                              fontSize: 17, fontWeight: FontWeight.bold)),
                      Text(
                        '${ex.series} × ${ex.repeticoes} • descanso ${ex.descanso}s',
                        style: const TextStyle(color: Colors.white54),
                      ),
                    ],
                  ),
                ),
                PopupMenuButton<String>(
                  onSelected: (v) {
                    if (v == 'editar') {
                      _editarExercicio(t, ex: ex);
                    } else {
                      _removerExercicio(t, ex);
                    }
                  },
                  itemBuilder: (_) => const [
                    PopupMenuItem(value: 'editar', child: Text('Editar')),
                    PopupMenuItem(value: 'remover', child: Text('Remover')),
                  ],
                ),
              ],
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                ActionChip(
                  avatar: const Icon(Icons.fitness_center, size: 16),
                  label: Text('${fmtCarga(ex.carga)} kg'),
                  onPressed: () => _editarCarga(ex),
                ),
                if (ultima != null && ultima != ex.carga)
                  Padding(
                    padding: const EdgeInsets.only(left: 10),
                    child: Text(
                      'última vez: ${fmtCarga(ultima)} kg',
                      style: const TextStyle(color: Colors.white38, fontSize: 12),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: List.generate(
                ex.series,
                (i) => _bolinha(i, i < feitas, () => _marcarSerie(ex, i)),
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: appState,
      builder: (context, _) {
        final t = _treino;
        if (t == null) {
          return Scaffold(
            appBar: AppBar(),
            body: const Center(child: Text('Treino não encontrado.')),
          );
        }
        return Scaffold(
          appBar: AppBar(
            title: Text(t.dia),
            actions: [
              IconButton(
                icon: const Icon(Icons.auto_awesome, color: Colors.blueAccent),
                tooltip: 'Sugerir progressão (IA)',
                onPressed: () => _sugerir(t),
              ),
            ],
            bottom: _carregando
                ? const PreferredSize(
                    preferredSize: Size.fromHeight(3),
                    child: LinearProgressIndicator(minHeight: 3),
                  )
                : null,
          ),
          body: ListView(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 100),
            children: [
              if (t.exercicios.isEmpty)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 40),
                  child: Text(
                    'Nenhum exercício ainda.\nToque no + para adicionar.',
                    textAlign: TextAlign.center,
                  ),
                ),
              ...t.exercicios.map<Widget>((ex) => _cartaoExercicio(t, ex)),
              if (t.exercicios.isNotEmpty) ...[
                const SizedBox(height: 8),
                FilledButton.icon(
                  onPressed: () => _finalizar(t),
                  icon: const Icon(Icons.flag),
                  label: const Text('Finalizar treino'),
                ),
              ],
            ],
          ),
          floatingActionButton: FloatingActionButton(
            backgroundColor: Colors.cyanAccent,
            onPressed: () => _editarExercicio(t),
            child: const Icon(Icons.add, color: Colors.black),
          ),
          bottomNavigationBar: _total > 0 ? _barraDescanso() : null,
        );
      },
    );
  }
}

class _Arquivo {
  final Uint8List bytes;
  final String mime;
  _Arquivo(this.bytes, this.mime);
}

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  bool _carregando = false;

  String _mimePorExtensao(String? ext) {
    switch ((ext ?? '').toLowerCase()) {
      case 'pdf':
        return 'application/pdf';
      case 'png':
        return 'image/png';
      case 'webp':
        return 'image/webp';
      default:
        return 'image/jpeg';
    }
  }

  Future<_Arquivo?> _escolher(String origem) async {
    if (origem == 'camera') {
      final foto = await ImagePicker()
          .pickImage(
              source: ImageSource.camera,
              imageQuality: 85,
              maxWidth: 1800,
              maxHeight: 1800);
      if (foto == null) return null;
      return _Arquivo(await foto.readAsBytes(), 'image/jpeg');
    }
    final r = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: appState.provedor == 'groq'
          ? ['jpg', 'jpeg', 'png', 'webp']
          : ['pdf', 'jpg', 'jpeg', 'png', 'webp'],
      withData: true,
    );
    if (r == null || r.files.isEmpty) return null;
    final f = r.files.single;
    Uint8List? bytes = f.bytes;
    if (bytes == null && f.path != null) {
      bytes = await File(f.path!).readAsBytes();
    }
    if (bytes == null) return null;
    return _Arquivo(bytes, _mimePorExtensao(f.extension));
  }

  Future<void> _importar(String origem) async {
    if (!await garantirChave(context)) return;
    _Arquivo? arq;
    try {
      arq = await _escolher(origem);
    } catch (e) {
      if (mounted) aviso(context, 'Erro ao abrir o arquivo: $e');
      return;
    }
    if (arq == null || !mounted) return;

    setState(() => _carregando = true);
    try {
      final novos = await IaService.lerPlanilha(arq.bytes, arq.mime);
      if (novos.isEmpty) {
        if (mounted) aviso(context, 'Não encontrei treinos nesse arquivo.');
      } else {
        appState.treinos.addAll(novos);
        await appState.salvar();
        if (mounted) aviso(context, '${novos.length} treino(s) adicionado(s)!');
      }
    } catch (e) {
      if (mounted) aviso(context, mensagemErro(e));
    } finally {
      if (mounted) setState(() => _carregando = false);
    }
  }

  Future<void> _criarManual() async {
    final nome = await pedirTexto(
      context,
      titulo: 'Nome do treino',
      dica: 'Ex.: Treino A - Peito e Tríceps',
    );
    if (nome == null || nome.isEmpty || !mounted) return;
    final grupos = await pedirTexto(
      context,
      titulo: 'Grupos musculares',
      dica: 'Ex.: Peito, Tríceps (separe por vírgula)',
    );
    if (!mounted) return;
    final lista = (grupos ?? '')
        .split(',')
        .map((g) => g.trim())
        .where((g) => g.isNotEmpty)
        .toList();
    final t = Treino(id: novoId(), dia: nome, grupos: lista, exercicios: []);
    appState.treinos.add(t);
    await appState.salvar();
    if (!mounted) return;
    Navigator.push(context,
        MaterialPageRoute(builder: (_) => TreinoScreen(treinoId: t.id)));
  }

  Future<void> _renomear(Treino t) async {
    final nome = await pedirTexto(context, titulo: 'Renomear treino', inicial: t.dia);
    if (nome == null || nome.isEmpty) return;
    t.dia = nome;
    await appState.salvar();
  }

  Future<void> _excluir(Treino t) async {
    final ok = await confirmar(
        context, 'Excluir treino', 'Excluir "${t.dia}"? O histórico é mantido.');
    if (!ok) return;
    appState.treinos.removeWhere((x) => x.id == t.id);
    await appState.salvar();
  }

  void _menuNovo() {
    showModalBottomSheet(
      context: context,
      backgroundColor: kFundoCard,
      builder: (context) => Wrap(
        children: [
          ListTile(
            leading: const Icon(Icons.camera_alt, color: Colors.cyanAccent),
            title: const Text('Tirar foto da planilha'),
            onTap: () {
              Navigator.pop(context);
              _importar('camera');
            },
          ),
          ListTile(
            leading: const Icon(Icons.picture_as_pdf, color: Colors.blueAccent),
            title: Text(appState.provedor == 'groq'
                ? 'Carregar imagem'
                : 'Carregar PDF / imagem'),
            onTap: () {
              Navigator.pop(context);
              _importar('file');
            },
          ),
          ListTile(
            leading: const Icon(Icons.edit_note, color: Colors.white70),
            title: const Text('Criar manualmente'),
            onTap: () {
              Navigator.pop(context);
              _criarManual();
            },
          ),
        ],
      ),
    );
  }

  Widget _vazio() {
    return const Center(
      child: Padding(
        padding: EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.fitness_center, size: 72, color: Colors.white24),
            SizedBox(height: 16),
            Text(
              'Nenhum treino ainda.\nToque em "Novo treino" para ler uma planilha ou criar o seu.',
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: appState,
      builder: (context, _) {
        final treinos = appState.treinos;
        return Scaffold(
          appBar: AppBar(
            title: const Text(
              'Treino AI',
              style: TextStyle(fontWeight: FontWeight.bold, color: Colors.cyanAccent),
            ),
            actions: [
              IconButton(
                icon: const Icon(Icons.history),
                tooltip: 'Histórico',
                onPressed: () => Navigator.push(context,
                    MaterialPageRoute(builder: (_) => const HistoricoScreen())),
              ),
              IconButton(
                icon: const Icon(Icons.settings),
                tooltip: 'Configurações',
                onPressed: () => Navigator.push(context,
                    MaterialPageRoute(builder: (_) => const ConfigScreen())),
              ),
            ],
            bottom: _carregando
                ? const PreferredSize(
                    preferredSize: Size.fromHeight(3),
                    child: LinearProgressIndicator(minHeight: 3),
                  )
                : null,
          ),
          body: treinos.isEmpty
              ? _vazio()
              : ListView.builder(
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 100),
                  itemCount: treinos.length,
                  itemBuilder: (context, index) {
                    final t = treinos[index];
                    var resumo = '${t.exercicios.length} exercícios';
                    if (t.ultimoTreino != null) {
                      resumo = '$resumo • último: ${fmtData(t.ultimoTreino)}';
                    }
                    return Card(
                      color: Theme.of(context).colorScheme.surface,
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(16)),
                      margin: const EdgeInsets.only(bottom: 12),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(16),
                        onTap: () => Navigator.push(
                          context,
                          MaterialPageRoute(
                              builder: (_) => TreinoScreen(treinoId: t.id)),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.all(16),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      t.dia,
                                      style: const TextStyle(
                                          fontSize: 20, fontWeight: FontWeight.bold),
                                    ),
                                  ),
                                  PopupMenuButton<String>(
                                    onSelected: (v) {
                                      if (v == 'renomear') {
                                        _renomear(t);
                                      } else {
                                        _excluir(t);
                                      }
                                    },
                                    itemBuilder: (_) => const [
                                      PopupMenuItem(
                                          value: 'renomear', child: Text('Renomear')),
                                      PopupMenuItem(
                                          value: 'excluir', child: Text('Excluir')),
                                    ],
                                  ),
                                ],
                              ),
                              if (t.grupos.isNotEmpty) ...[
                                const SizedBox(height: 4),
                                Wrap(
                                  spacing: 8,
                                  children: t.grupos
                                      .map<Widget>((g) => Chip(
                                            label: Text(
                                              g,
                                              style: const TextStyle(
                                                  color: Colors.black,
                                                  fontWeight: FontWeight.bold),
                                            ),
                                            backgroundColor: Colors.cyanAccent,
                                            visualDensity: VisualDensity.compact,
                                          ))
                                      .toList(),
                                ),
                              ],
                              const SizedBox(height: 8),
                              Text(resumo,
                                  style: const TextStyle(color: Colors.white54)),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
          floatingActionButton: FloatingActionButton.extended(
            backgroundColor: Colors.cyanAccent,
            icon: const Icon(Icons.add, color: Colors.black),
            label: const Text(
              'Novo treino',
              style: TextStyle(color: Colors.black, fontWeight: FontWeight.bold),
            ),
            onPressed: _menuNovo,
          ),
        );
      },
    );
  }
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await appState.carregar();
  runApp(const WorkoutApp());
}

class WorkoutApp extends StatelessWidget {
  const WorkoutApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Treino AI',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        brightness: Brightness.dark,
        scaffoldBackgroundColor: const Color(0xFF121212),
        primaryColor: Colors.cyanAccent,
        colorScheme: const ColorScheme.dark(
          primary: Colors.cyanAccent,
          secondary: Colors.blueAccent,
          surface: Color(0xFF1E1E1E),
        ),
        fontFamily: 'Roboto',
        appBarTheme: const AppBarTheme(
          backgroundColor: Color(0xFF1E1E1E),
          elevation: 0,
        ),
      ),
      home: const HomeScreen(),
    );
  }
}
