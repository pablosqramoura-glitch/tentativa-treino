import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/services.dart';
import 'package:geolocator/geolocator.dart';
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';
import 'package:health/health.dart';
import 'package:http/http.dart' as http;
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player/video_player.dart';

import 'catalogo_treinos.dart';

String novoId() => DateTime.now().microsecondsSinceEpoch.toString();

/// Versão do app (manter igual à do pubspec.yaml). Vai no backup em arquivo.
const String kVersaoApp = '2.6.0';

/// Identidade visual (Âmbar Forja 2.6.0): fundo quase preto quente, cartões
/// marrom escuro e UM único acento âmbar-laranja. Para ajustar o visual,
/// mexa só aqui e no ThemeData do WorkoutApp — o resto do app usa estas constantes.
const Color kAmbar = Color(0xFFFF9F37); // âmbar forja — o acento único
const Color kAmbarDescanso = Color(0xFFFFB224); // timer de descanso
const Color kFundoApp = Color(0xFF141210); // fundo das telas
const Color kBordaSutil = Color(0xFF2E2620); // borda sutil dos cartões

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

String? textoOuNulo(dynamic v) {
  final s = '${v ?? ''}'.trim();
  return s.isEmpty ? null : s;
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

/// Só o dia, sem a hora: dd/MM/aaaa.
String fmtDia(String? iso) {
  if (iso == null) return '';
  final d = DateTime.tryParse(iso);
  if (d == null) return '';
  final l = d.toLocal();
  String dois(int n) => n.toString().padLeft(2, '0');
  return '${dois(l.day)}/${dois(l.month)}/${l.year}';
}

/// Segundos em "mm:ss" (ex.: 90 → "01:30").
String fmtMmSs(int segundos) {
  final s = segundos.clamp(0, 359999);
  final mm = (s ~/ 60).toString().padLeft(2, '0');
  final ss = (s % 60).toString().padLeft(2, '0');
  return '$mm:$ss';
}

/// Segundos de execução de um exercício de tempo, a partir de
/// [Exercicio.repeticoes] ("30 s", "45s", "1 min", "1:30"). Null quando a
/// repetição não é tempo (ex.: "8-12"). Distância ("5 km", "400 m") também
/// não é tempo.
int? segundosDeTempo(String repeticoes) {
  final r = repeticoes.trim().toLowerCase();
  final mmss = RegExp(r'^(\d{1,2}):(\d{2})$').firstMatch(r);
  if (mmss != null) {
    final s = int.parse(mmss.group(1)!) * 60 + int.parse(mmss.group(2)!);
    return s > 0 ? s : null;
  }
  final seg =
      RegExp(r'^(\d+(?:[.,]\d+)?)\s*(s|seg|segs|segundo|segundos)$')
          .firstMatch(r);
  if (seg != null) {
    final s = double.parse(seg.group(1)!.replaceAll(',', '.')).round();
    return s > 0 ? s : null;
  }
  final min =
      RegExp(r'^(\d+(?:[.,]\d+)?)\s*(min|mins|minuto|minutos)$')
          .firstMatch(r);
  if (min != null) {
    final s = (double.parse(min.group(1)!.replaceAll(',', '.')) * 60).round();
    return s > 0 ? s : null;
  }
  return null;
}

/// Exercícios de tempo (isométricos) conhecidos pelo nome. Servem para o
/// timer aparecer mesmo quando a duração não está gravada em
/// [Exercicio.repeticoes] — aí vale o padrão de 60 s.
const _exerciciosDeTempo = {'prancha', 'prancha lateral'};

/// Verdadeiro quando o exercício é de tempo: duração gravada em
/// [Exercicio.repeticoes] ou nome conhecido de isométrico.
bool ehExercicioDeTempo(Exercicio ex) =>
    segundosDeTempo(ex.repeticoes) != null ||
    _exerciciosDeTempo.contains(ex.nome.trim().toLowerCase());

/// Duração do timer de execução: a gravada no exercício, ou 60 s quando não
/// há duração gravada.
int duracaoTempo(Exercicio ex) => segundosDeTempo(ex.repeticoes) ?? 60;

/// Distância em km com 1 casa ("3,2 km").
String fmtKm(double metros) =>
    '${(metros / 1000).toStringAsFixed(1).replaceAll('.', ',')} km';

/// Ritmo em min/km ("5:42 /km"); '--:-- /km' quando não há distância.
String fmtRitmo(double segundosPorKm) {
  if (segundosPorKm <= 0 || segundosPorKm.isInfinite) return '--:-- /km';
  final total = segundosPorKm.round();
  return '${total ~/ 60}:${(total % 60).toString().padLeft(2, '0')} /km';
}

/// Batimentos do relógio, lidos no celular via Health Connect (o Samsung
/// Health sincroniza os dados do Galaxy Watch lá). Não é ao vivo no
/// relógio: mostrar o batimento AO VIVO na tela do relógio exigiria um app
/// Wear OS nativo (projeto separado). Aqui o app lê a amostra mais recente
/// (até 30 min atrás) e mostra no treino, no descanso e nas configurações.
class FrequenciaCardiaca {
  FrequenciaCardiaca._();

  static final Health _health = Health();

  /// Último batimento lido (bpm) e quando foi medido. Null = sem leitura.
  static int? ultimoBpm;
  static DateTime? ultimaMedicao;

  /// Motivo da última falha (para mostrar na tela, sem detalhe técnico).
  static String? ultimoErro;

  /// Pede a permissão do Health Connect (só na primeira vez) e lê o
  /// batimento mais recente. Retorna null quando não há leitura ou quando o
  /// Health Connect não está disponível; nesse caso [ultimoErro] explica.
  static Future<int?> lerUltimo() async {
    try {
      await _health.configure();
      final tem = await _health.hasPermissions([HealthDataType.HEART_RATE]);
      if (tem != true) {
        final ok = await _health.requestAuthorization(
          [HealthDataType.HEART_RATE],
          permissions: [HealthDataAccess.READ],
        );
        if (!ok) {
          ultimoErro = 'Permissão negada no Health Connect.';
          return null;
        }
      }
      final agora = DateTime.now();
      final pontos = await _health.getHealthDataFromTypes(
        types: [HealthDataType.HEART_RATE],
        startTime: agora.subtract(const Duration(minutes: 30)),
        endTime: agora,
      );
      HealthDataPoint? recente;
      for (final p in pontos) {
        if (p.value is NumericHealthValue) {
          if (recente == null || p.dateFrom.isAfter(recente.dateFrom)) {
            recente = p;
          }
        }
      }
      if (recente == null) {
        ultimoErro = 'Sem batimento recente no Health Connect.';
        return null;
      }
      ultimoBpm = (recente.value as NumericHealthValue).numericValue.round();
      ultimaMedicao = recente.dateFrom;
      ultimoErro = null;
      return ultimoBpm;
    } catch (_) {
      ultimoErro =
          'Health Connect indisponível — confira se o app Health Connect está instalado e se o relógio sincroniza com ele.';
      return null;
    }
  }

  /// Texto curto para a tela ("82 bpm" ou "—").
  static String get rotulo => ultimoBpm == null ? '—' : '$ultimoBpm bpm';
}

/// GPS da corrida: distância, tempo e ritmo ao vivo, e a rota desenhada
/// depois (sem mapa e sem chave de API — o trajeto é desenhado num canvas
/// com os pontos do GPS). Só funciona com o app aberto e o GPS ligado.
class CorridaTracker {
  CorridaTracker({required this.aoAtualizar});

  final VoidCallback aoAtualizar;

  StreamSubscription<Position>? _sub;
  Timer? _relogio;
  final List<Position> pontos = [];
  DateTime? _inicio;
  DateTime? _fim;

  bool get rodando => _sub != null;
  bool get temDados => pontos.isNotEmpty;

  /// Distância percorrida em metros (soma dos trechos entre pontos).
  double get distanciaM {
    var total = 0.0;
    for (var i = 1; i < pontos.length; i++) {
      total += Geolocator.distanceBetween(
        pontos[i - 1].latitude,
        pontos[i - 1].longitude,
        pontos[i].latitude,
        pontos[i].longitude,
      );
    }
    return total;
  }

  Duration get decorrido {
    final ini = _inicio;
    if (ini == null) return Duration.zero;
    return (_fim ?? DateTime.now()).difference(ini);
  }

  /// Segundos por km (0 quando não há distância).
  double get segundosPorKm {
    if (distanciaM < 10 || decorrido.inSeconds <= 0) return 0;
    return decorrido.inSeconds / (distanciaM / 1000);
  }

  String get resumo {
    if (!temDados) return '';
    return '${fmtKm(distanciaM)} • ${fmtMmSs(decorrido.inSeconds)} • ${fmtRitmo(segundosPorKm)}';
  }

  /// Liga o GPS. Retorna null quando ligou, ou a mensagem do problema.
  Future<String?> iniciar() async {
    if (rodando) return null;
    if (!await Geolocator.isLocationServiceEnabled()) {
      return 'Ative o GPS do celular para registrar a rota.';
    }
    var perm = await Geolocator.checkPermission();
    if (perm == LocationPermission.denied) {
      perm = await Geolocator.requestPermission();
    }
    if (perm == LocationPermission.denied ||
        perm == LocationPermission.deniedForever) {
      return 'Permissão de localização negada — libere em Ajustes > Treino AI > Localização.';
    }
    _inicio = DateTime.now();
    _fim = null;
    pontos.clear();
    _sub = Geolocator.getPositionStream(
      locationSettings: const LocationSettings(
        accuracy: LocationAccuracy.best,
        distanceFilter: 5,
      ),
    ).listen((p) {
      pontos.add(p);
      aoAtualizar();
    });
    _relogio =
        Timer.periodic(const Duration(seconds: 1), (_) => aoAtualizar());
    return null;
  }

  void parar() {
    _sub?.cancel();
    _sub = null;
    _relogio?.cancel();
    _relogio = null;
    _fim ??= DateTime.now();
    aoAtualizar();
  }

  void descartar() {
    parar();
    pontos.clear();
    _inicio = null;
    _fim = null;
  }
}

/// Desenha a rota da corrida num canvas (sem mapa, sem chave de API).
class _RotaPainter extends CustomPainter {
  final List<Position> pontos;
  _RotaPainter(this.pontos);

  @override
  void paint(Canvas canvas, Size size) {
    if (pontos.length < 2) return;
    var minLat = pontos.first.latitude;
    var maxLat = minLat;
    var minLng = pontos.first.longitude;
    var maxLng = minLng;
    for (final p in pontos) {
      if (p.latitude < minLat) minLat = p.latitude;
      if (p.latitude > maxLat) maxLat = p.latitude;
      if (p.longitude < minLng) minLng = p.longitude;
      if (p.longitude > maxLng) maxLng = p.longitude;
    }
    final dLat = (maxLat - minLat).abs() < 0.0001 ? 0.0001 : maxLat - minLat;
    final dLng = (maxLng - minLng).abs() < 0.0001 ? 0.0001 : maxLng - minLng;
    const pad = 16.0;
    Offset para(Position p) => Offset(
          pad + (p.longitude - minLng) / dLng * (size.width - pad * 2),
          pad +
              (1 - (p.latitude - minLat) / dLat) * (size.height - pad * 2),
        );
    final caminho = Path()
      ..moveTo(para(pontos.first).dx, para(pontos.first).dy);
    for (var i = 1; i < pontos.length; i++) {
      caminho.lineTo(para(pontos[i]).dx, para(pontos[i]).dy);
    }
    canvas.drawPath(
      caminho,
      Paint()
        ..color = kAmbar
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );
    // Início (âmbar forja) e fim (âmbar).
    canvas.drawCircle(para(pontos.first), 6, Paint()..color = kAmbar);
    canvas.drawCircle(para(pontos.last), 6, Paint()..color = kAmbarDescanso);
  }

  @override
  bool shouldRepaint(covariant _RotaPainter old) => old.pontos != pontos;
}

class Exercicio {
  String nome;
  int series;
  String repeticoes;
  int descanso;
  double carga;
  String? nomeEn; // nome em inglês, usado para achar a imagem

  Exercicio({
    required this.nome,
    this.series = 3,
    this.repeticoes = '10-12',
    this.descanso = 60,
    this.carga = 0,
    this.nomeEn,
  });

  factory Exercicio.fromJson(Map<String, dynamic> j) => Exercicio(
        nome: '${j['nome'] ?? 'Exercício'}',
        series: paraInt(j['series'], 3).clamp(1, 20).toInt(),
        repeticoes: '${j['repeticoes'] ?? '10'}',
        descanso: paraInt(j['descanso'], 60).clamp(0, 600).toInt(),
        carga: paraDouble(j['carga'], 0),
        nomeEn: textoOuNulo(j['nomeEn']),
      );

  Map<String, dynamic> toJson() => {
        'nome': nome,
        'series': series,
        'repeticoes': repeticoes,
        'descanso': descanso,
        'carga': carga,
        'nomeEn': nomeEn,
      };
}

class Treino {
  String id;
  String dia;
  List<String> grupos;
  List<Exercicio> exercicios;
  String? ultimoTreino;

  /// Versão alternativa do dia (com ou sem equipamentos). [exercicios] é sempre
  /// a lista ativa; [modoSem] diz se a lista ativa é a versão sem equipamentos.
  List<Exercicio> exerciciosAlt;
  bool modoSem;

  Treino({
    required this.id,
    required this.dia,
    required this.grupos,
    required this.exercicios,
    this.ultimoTreino,
    List<Exercicio>? exerciciosAlt,
    this.modoSem = false,
  }) : exerciciosAlt = exerciciosAlt ?? [];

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
    final alt = <Exercicio>[];
    final a = j['exerciciosAlt'];
    if (a is List) {
      for (final item in a) {
        alt.add(Exercicio.fromJson(Map<String, dynamic>.from(item as Map)));
      }
    }
    return Treino(
      id: j['id']?.toString() ?? novoId(),
      dia: '${j['dia'] ?? 'Treino'}',
      grupos: grupos,
      exercicios: exercicios,
      ultimoTreino: j['ultimoTreino']?.toString(),
      exerciciosAlt: alt,
      modoSem: j['modoSem'] == true,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'dia': dia,
        'gruposMusculares': grupos,
        'exercicios': exercicios.map((e) => e.toJson()).toList(),
        'ultimoTreino': ultimoTreino,
        'exerciciosAlt': exerciciosAlt.map((e) => e.toJson()).toList(),
        'modoSem': modoSem,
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

  /// Resumo da corrida, quando houve GPS (ex.: "3,2 km • 18:24 • 5:45 /km").
  /// Null para treinos sem corrida; backups antigos não têm o campo.
  final String? corridaResumo;

  Sessao({
    required this.id,
    required this.data,
    required this.treinoId,
    required this.treinoNome,
    required this.itens,
    this.corridaResumo,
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
      corridaResumo: textoOuNulo(j['corridaResumo']),
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'data': data,
        'treinoId': treinoId,
        'treinoNome': treinoNome,
        'itens': itens.map((i) => i.toJson()).toList(),
        'corridaResumo': corridaResumo,
      };
}

/// Uma pesagem (data ISO + peso em kg). Histórico em `pesagens_v1`.
class Pesagem {
  final String data;
  final double peso;

  Pesagem({required this.data, required this.peso});

  factory Pesagem.fromJson(Map<String, dynamic> j) => Pesagem(
        data: '${j['data'] ?? ''}',
        peso: paraDouble(j['peso'], 0),
      );

  Map<String, dynamic> toJson() => {'data': data, 'peso': peso};
}

/// Medidas corporais em cm. Cada campo é opcional, mas ao menos um precisa
/// estar preenchido. Histórico em `medidas_v1`.
class Medida {
  final String data;
  final double? peito;
  final double? cintura;
  final double? braco;
  final double? coxa;
  final double? quadril;

  Medida({
    required this.data,
    this.peito,
    this.cintura,
    this.braco,
    this.coxa,
    this.quadril,
  });

  factory Medida.fromJson(Map<String, dynamic> j) => Medida(
        data: '${j['data'] ?? ''}',
        peito: j['peito'] == null ? null : paraDouble(j['peito'], 0),
        cintura: j['cintura'] == null ? null : paraDouble(j['cintura'], 0),
        braco: j['braco'] == null ? null : paraDouble(j['braco'], 0),
        coxa: j['coxa'] == null ? null : paraDouble(j['coxa'], 0),
        quadril: j['quadril'] == null ? null : paraDouble(j['quadril'], 0),
      );

  Map<String, dynamic> toJson() => {
        'data': data,
        if (peito != null) 'peito': peito,
        if (cintura != null) 'cintura': cintura,
        if (braco != null) 'braco': braco,
        if (coxa != null) 'coxa': coxa,
        if (quadril != null) 'quadril': quadril,
      };

  bool get temAlguma =>
      peito != null ||
      cintura != null ||
      braco != null ||
      coxa != null ||
      quadril != null;

  /// Valor de uma medida pelo nome ('Peito', 'Cintura', 'Braço', 'Coxa',
  /// 'Quadril'). null se não foi registrada nessa entrada.
  double? valorDe(String campo) {
    switch (campo) {
      case 'Peito':
        return peito;
      case 'Cintura':
        return cintura;
      case 'Braço':
        return braco;
      case 'Coxa':
        return coxa;
      case 'Quadril':
        return quadril;
      default:
        return null;
    }
  }
}

/// Campos de medida (na ordem em que aparecem na tela).
const List<String> kCamposMedida = [
  'Peito',
  'Cintura',
  'Braço',
  'Coxa',
  'Quadril',
];

/// Foto de evolução. Só o nome do arquivo fica no SharedPreferences
/// (`fotos_v1`); o arquivo em si vive no diretório de documentos do app e
/// NUNCA sai do aparelho (sem upload, sem IA, sem nuvem).
class FotoEvolucao {
  final String id;
  final String data;
  final String arquivo;

  FotoEvolucao({required this.id, required this.data, required this.arquivo});

  factory FotoEvolucao.fromJson(Map<String, dynamic> j) => FotoEvolucao(
        id: j['id']?.toString() ?? novoId(),
        data: '${j['data'] ?? ''}',
        arquivo: '${j['arquivo'] ?? ''}',
      );

  Map<String, dynamic> toJson() =>
      {'id': id, 'data': data, 'arquivo': arquivo};
}

/// Um recorde pessoal batido numa sessão (não é salvo: é calculado na hora
/// comparando a sessão nova com o histórico).
class Recorde {
  final String nome;
  final double cargaAnterior;
  final double cargaNova;

  Recorde({
    required this.nome,
    required this.cargaAnterior,
    required this.cargaNova,
  });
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

const List<String> kTiposPrograma = ['Musculação', 'Calistenia', 'Corrida', 'Outro'];

/// Equipamentos que o aluno pode marcar. OPCIONAL: lista vazia = sem filtro
/// nenhum (o app se comporta exatamente como antes, usando só "Onde você treina").
const List<String> kEquipamentos = [
  'Barra',
  'Halteres',
  'Máquinas',
  'Polia/Crossover',
  'Banco',
  'Barra fixa',
  'Paralelas',
  'Kettlebell',
  'Elástico',
  'Esteira/Bicicleta',
  'Bola',
  'Rolo',
  'Anilha',
  'Bolinha',
  'Nenhum — só peso do corpo',
];

/// Perfil do aluno, usado para a IA montar o treino. Todos os campos são
/// opcionais: perfil vazio não muda nada na geração.
class PerfilUsuario {
  double? alturaCm;
  double? pesoKg;
  String sexo;
  int? idade;
  String objetivo;
  String nivel;

  PerfilUsuario({
    this.alturaCm,
    this.pesoKg,
    this.sexo = '',
    this.idade,
    this.objetivo = '',
    this.nivel = '',
  });

  factory PerfilUsuario.vazio() => PerfilUsuario();

  bool get preenchido =>
      alturaCm != null || pesoKg != null || sexo.isNotEmpty || idade != null;

  double? get imc {
    final a = alturaCm;
    final p = pesoKg;
    if (a == null || p == null || a <= 0 || p <= 0) return null;
    final m = a / 100;
    return p / (m * m);
  }

  String get imcRotulo {
    final v = imc;
    if (v == null) return '';
    final cat = v < 18.5
        ? 'abaixo do peso'
        : v < 25
            ? 'peso saudável'
            : v < 30
                ? 'sobrepeso'
                : 'obesidade';
    return 'IMC ${v.toStringAsFixed(1)} ($cat)';
  }

  String descricaoParaIa() {
    if (!preenchido && objetivo.isEmpty && nivel.isEmpty) return '';
    final partes = <String>[];
    if (alturaCm != null) partes.add('altura ${alturaCm!.toStringAsFixed(0)} cm');
    if (pesoKg != null) partes.add('peso ${pesoKg!.toStringAsFixed(1)} kg');
    if (sexo.isNotEmpty) partes.add('sexo $sexo');
    if (idade != null) partes.add('idade $idade anos');
    final imcTxt = imcRotulo;
    if (imcTxt.isNotEmpty) partes.add(imcTxt);
    if (objetivo.isNotEmpty) partes.add('objetivo $objetivo');
    if (nivel.isNotEmpty) partes.add('nível $nivel');
    return partes.join(', ');
  }

  factory PerfilUsuario.fromJson(Map<String, dynamic> j) => PerfilUsuario(
        alturaCm: j['alturaCm'] == null ? null : paraDouble(j['alturaCm'], 0),
        pesoKg: j['pesoKg'] == null ? null : paraDouble(j['pesoKg'], 0),
        sexo: '${j['sexo'] ?? ''}',
        idade: j['idade'] == null ? null : paraInt(j['idade'], 0),
        objetivo: '${j['objetivo'] ?? ''}',
        nivel: '${j['nivel'] ?? ''}',
      );

  Map<String, dynamic> toJson() => {
        'alturaCm': alturaCm,
        'pesoKg': pesoKg,
        'sexo': sexo,
        'idade': idade,
        'objetivo': objetivo,
        'nivel': nivel,
      };
}

/// Equipamentos que um exercício exige, inferidos pelo nome (pt/en).
/// Retorna vazio para exercícios de peso do corpo.
Set<String> equipamentosNecessarios(String nomePt, [String? nomeEn]) {
  final t = normalizar('$nomePt ${nomeEn ?? ''}');
  final req = <String>{};
  if (t.contains('barbell') || t.contains('barra') && !t.contains('barra fixa')) {
    req.add('Barra');
  }
  if (t.contains('dumbbell') || t.contains('halter')) req.add('Halteres');
  if (t.contains('machine') ||
      t.contains('maquina') ||
      t.contains('smith') ||
      t.contains('leg press') ||
      t.contains('cadeira') ||
      t.contains('peck deck') ||
      t.contains('hack squat') ||
      t.contains('leg extension') ||
      t.contains('leg curl')) {
    req.add('Máquinas');
  }
  if (t.contains('cable') ||
      t.contains('polia') ||
      t.contains('pulley') ||
      t.contains('crossover') ||
      t.contains('face pull')) {
    req.add('Polia/Crossover');
  }
  if (t.contains('pullup') ||
      t.contains('chin up') ||
      t.contains('barra fixa') ||
      t.contains('hanging leg raise')) {
    req.add('Barra fixa');
  }
  if (t.contains('dips') || t.contains('paralelas')) req.add('Paralelas');
  if (t.contains('kettlebell')) req.add('Kettlebell');
  if (t.contains('treadmill') ||
      t.contains('esteira') ||
      t.contains('bicicleta') ||
      t.contains('elliptical') ||
      t.contains('rowing')) {
    req.add('Esteira/Bicicleta');
  }
  // Bola e bolinha de massagem: "bolinha" contém "bola", então testa antes.
  if (t.contains('bolinha')) req.add('Bolinha');
  if (t.contains('bola') && !t.contains('bolinha')) req.add('Bola');
  if (t.contains('rolo')) req.add('Rolo');
  if (t.contains('anilha')) req.add('Anilha');
  // Banco: só conta quando o nome fala de banco/supino sem ser barra/halter
  // (esses já foram capturados acima); "bench" sozinho é apoio.
  if ((t.contains('bench') || t.contains('banco')) &&
      !t.contains('bench press')) req.add('Banco');
  return req;
}

/// true se o exercício pode ser feito com os equipamentos marcados.
/// Lista vazia (ou sem marcação) = sem filtro: tudo é permitido.
bool exercicioCompativel(String nomePt, String? nomeEn, List<String> equipamentos) {
  if (equipamentos.isEmpty) return true;
  if (equipamentos.contains('Nenhum — só peso do corpo')) {
    return ehSemEquipamento(nomePt);
  }
  final req = equipamentosNecessarios(nomePt, nomeEn);
  if (req.isEmpty) return true;
  return req.every((e) => equipamentos.contains(e));
}

String rotuloCarga(double carga, String tipo) =>
    (carga == 0 && tipo != 'Musculação') ? 'Peso do corpo' : '${fmtCarga(carga)} kg';

/// Um "treino" completo (ex.: ABCD, calistenia, corrida) com vários dias.
class Programa {
  String id;
  String nome;
  String tipo;
  List<Treino> dias;

  Programa({
    required this.id,
    required this.nome,
    this.tipo = 'Musculação',
    required this.dias,
  });

  factory Programa.fromJson(Map<String, dynamic> j) {
    final dias = <Treino>[];
    final l = j['dias'];
    if (l is List) {
      for (final d in l) {
        dias.add(Treino.fromJson(Map<String, dynamic>.from(d as Map)));
      }
    }
    return Programa(
      id: j['id']?.toString() ?? novoId(),
      nome: '${j['nome'] ?? 'Meu treino'}',
      tipo: '${j['tipo'] ?? 'Musculação'}',
      dias: dias,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'nome': nome,
        'tipo': tipo,
        'dias': dias.map((d) => d.toJson()).toList(),
      };

  /// Data do último dia treinado deste programa (ISO), se houver.
  String? get ultimoTreinoEm {
    String? melhor;
    for (final d in dias) {
      final u = d.ultimoTreino;
      if (u != null && (melhor == null || u.compareTo(melhor) > 0)) melhor = u;
    }
    return melhor;
  }

  /// Sugestão do próximo dia: o seguinte ao último treinado (A -> B -> C -> D -> A).
  Treino? proximoDia() {
    if (dias.isEmpty) return null;
    var idx = -1;
    String? melhor;
    for (var i = 0; i < dias.length; i++) {
      final u = dias[i].ultimoTreino;
      if (u != null && (melhor == null || u.compareTo(melhor) > 0)) {
        melhor = u;
        idx = i;
      }
    }
    if (idx < 0) return dias.first;
    return dias[(idx + 1) % dias.length];
  }
}

/// Exercício da biblioteca: nome em português + nome em inglês (para achar a imagem).
class ExBib {
  final String nome;
  final String en;
  const ExBib(this.nome, this.en);
}

String semAcento(String s) {
  const de = 'àáâãäåèéêëìíîïòóôõöùúûüçñÀÁÂÃÄÅÈÉÊËÌÍÎÏÒÓÔÕÖÙÚÛÜÇÑ';
  const para = 'aaaaaaeeeeiiiiooooouuuucnAAAAAAEEEEIIIIOOOOOUUUUCN';
  final b = StringBuffer();
  for (final c in s.split('')) {
    final i = de.indexOf(c);
    b.write(i >= 0 && i < para.length ? para[i] : c);
  }
  return b.toString();
}

String normalizar(String s) =>
    semAcento(s).toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), ' ').trim();

const Map<String, List<ExBib>> kBiblioteca = {
  'Peito': [
    ExBib('Supino Reto com Barra', 'Barbell Bench Press'),
    ExBib('Supino Reto com Halteres', 'Dumbbell Bench Press'),
    ExBib('Supino Inclinado com Barra', 'Barbell Incline Bench Press'),
    ExBib('Supino Inclinado com Halteres', 'Incline Dumbbell Press'),
    ExBib('Supino Declinado com Barra', 'Decline Barbell Bench Press'),
    ExBib('Supino na Máquina', 'Machine Bench Press'),
    ExBib('Crucifixo Reto com Halteres', 'Dumbbell Flyes'),
    ExBib('Crucifixo Inclinado com Halteres', 'Incline Dumbbell Flyes'),
    ExBib('Crossover na Polia', 'Cable Crossover'),
    ExBib('Peck Deck (Voador)', 'Butterfly'),
    ExBib('Flexão de Braço', 'Pushups'),
    ExBib('Pullover com Halter', 'Bent-Arm Dumbbell Pullover'),
    ExBib('Supino com halteres na bola', 'Stability Ball Dumbbell Press'),
  ],
  'Costas': [
    ExBib('Puxada Frontal (Pulldown)', 'Wide-Grip Lat Pulldown'),
    ExBib('Puxada Fechada', 'Close-Grip Front Lat Pulldown'),
    ExBib('Barra Fixa', 'Pullups'),
    ExBib('Barra Fixa Supinada', 'Chin-Up'),
    ExBib('Remada Curvada com Barra', 'Bent Over Barbell Row'),
    ExBib('Remada Unilateral com Halter', 'One-Arm Dumbbell Row'),
    ExBib('Remada Sentada na Polia', 'Seated Cable Rows'),
    ExBib('Remada Cavalinho', 'T-Bar Row with Handle'),
    ExBib('Pulldown com Braços Estendidos', 'Straight-Arm Pulldown'),
    ExBib('Levantamento Terra', 'Barbell Deadlift'),
    ExBib('Hiperextensão Lombar', 'Hyperextensions (Back Extensions)'),
    ExBib('Superman', 'Superman'),
    ExBib('Remada com halteres com apoio no peito',
        'Chest-Supported Dumbbell Row'),
    ExBib('Remada sentada na máquina', 'Seated Machine Row'),
    ExBib('Remada alta sentada na polia', 'Seated High Cable Row'),
    ExBib('Remada Pendlay', 'Pendlay Row'),
    ExBib('Remada curvada com halteres', 'Bent-Over Dumbbell Row'),
    ExBib('Levantamento terra no Smith', 'Smith Machine Deadlift'),
    ExBib('Rotação de quadril 90/90', '90/90 Hip Crossover'),
    ExBib('Rolamento para V-sit', 'Rollover Into V-Sit'),
  ],
  'Ombros': [
    ExBib('Desenvolvimento com Barra', 'Barbell Shoulder Press'),
    ExBib('Desenvolvimento com Halteres', 'Dumbbell Shoulder Press'),
    ExBib('Desenvolvimento Arnold', 'Arnold Dumbbell Press'),
    ExBib('Elevação Lateral', 'Side Lateral Raise'),
    ExBib('Elevação Frontal', 'Front Dumbbell Raise'),
    ExBib('Crucifixo Inverso com Halteres', 'Reverse Flyes'),
    ExBib('Crucifixo Inverso na Máquina', 'Reverse Machine Flyes'),
    ExBib('Remada Alta', 'Upright Barbell Row'),
    ExBib('Face Pull', 'Face Pull'),
    ExBib('Encolhimento com Barra', 'Barbell Shrug'),
    ExBib('Encolhimento com Halteres', 'Dumbbell Shrug'),
    ExBib('Flexão Pike', 'Pike Push-Up'),
    ExBib('Crucifixo inverso inclinado com halteres',
        'Incline Dumbbell Reverse Fly'),
    ExBib('Rotação externa na polia', 'Cable External Rotation'),
    ExBib('Rotação interna na polia', 'Cable Internal Rotation'),
    ExBib('Rotação externa com halter apoiado no banco',
        'Bench-Supported Dumbbell External Rotation'),
    ExBib('Encolhimento na polia', 'Cable Shrug'),
    ExBib('Encolhimento na máquina', 'Machine Shrug'),
    ExBib('Encolhimento com barra atrás do corpo',
        'Behind-the-Back Barbell Shrug'),
  ],
  'Bíceps': [
    ExBib('Rosca Direta com Barra', 'Barbell Curl'),
    ExBib('Rosca Direta com Barra W', 'EZ-Bar Curl'),
    ExBib('Rosca Alternada com Halteres', 'Dumbbell Alternate Bicep Curl'),
    ExBib('Rosca Martelo', 'Hammer Curls'),
    ExBib('Rosca Scott', 'Preacher Curl'),
    ExBib('Rosca Concentrada', 'Concentration Curls'),
    ExBib('Rosca na Polia', 'Standing Biceps Cable Curl'),
    ExBib('Rosca Inclinada com Halteres', 'Incline Dumbbell Curl'),
    ExBib('Rosca martelo no banco Scott', 'Hammer Preacher Curl'),
  ],
  'Tríceps': [
    ExBib('Tríceps Pulley com Barra', 'Triceps Pushdown'),
    ExBib('Tríceps Corda', 'Triceps Pushdown - Rope Attachment'),
    ExBib('Tríceps Testa', 'EZ-Bar Skullcrusher'),
    ExBib('Tríceps Francês com Halter', 'Standing Dumbbell Triceps Extension'),
    ExBib('Tríceps Coice', 'Tricep Dumbbell Kickback'),
    ExBib('Mergulho no Banco', 'Bench Dips'),
    ExBib('Paralelas (Mergulho)', 'Dips - Triceps Version'),
    ExBib('Supino Fechado', 'Close-Grip Barbell Bench Press'),
    ExBib('Flexão Fechada', 'Push-Ups - Close Triceps Position'),
    ExBib('Tríceps na polia unilateral', 'Single-Arm Cable Tricep Extension'),
  ],
  'Quadríceps': [
    ExBib('Agachamento Livre', 'Barbell Full Squat'),
    ExBib('Agachamento Frontal', 'Front Barbell Squat'),
    ExBib('Agachamento Goblet', 'Goblet Squat'),
    ExBib('Agachamento no Smith', 'Smith Machine Squat'),
    ExBib('Hack Squat', 'Hack Squat'),
    ExBib('Leg Press 45°', 'Leg Press'),
    ExBib('Cadeira Extensora', 'Leg Extensions'),
    ExBib('Afundo com Halteres', 'Dumbbell Lunges'),
    ExBib('Passada (Avanço) com Barra', 'Barbell Walking Lunge'),
    ExBib('Agachamento Búlgaro', 'Split Squat with Dumbbells'),
    ExBib('Agachamento na parede com bola', 'Stability Ball Wall Squat'),
  ],
  'Posterior de Coxa': [
    ExBib('Mesa Flexora', 'Lying Leg Curls'),
    ExBib('Cadeira Flexora', 'Seated Leg Curl'),
    ExBib('Stiff com Barra', 'Stiff-Legged Barbell Deadlift'),
    ExBib('Levantamento Terra Romeno', 'Romanian Deadlift'),
    ExBib('Bom Dia', 'Good Morning'),
    ExBib('Flexora em Pé', 'Standing Leg Curl'),
    ExBib('Ponte Unilateral', 'Single Leg Glute Bridge'),
    ExBib('Flexão de pernas na bola', 'Stability Ball Leg Curl'),
    ExBib('Flexão nórdica', 'Nordic Hamstring Curl'),
    ExBib('Elevação glúteo-isquiotibial (GHR)', 'Glute-Ham Raise'),
  ],
  'Glúteos': [
    ExBib('Elevação Pélvica com Barra', 'Barbell Hip Thrust'),
    ExBib('Ponte de Glúteos', 'Butt Lift (Bridge)'),
    ExBib('Glúteo na Polia (Coice)', 'Glute Kickback'),
    ExBib('Cadeira Abdutora', 'Thigh Abductor'),
    ExBib('Cadeira Adutora', 'Thigh Adductor'),
    ExBib('Agachamento Sumô', 'Plie Dumbbell Squat'),
    ExBib('Afundo curtsey (reverência)', 'Curtsy Lunge'),
    ExBib('Coice de glúteo em quatro apoios', 'Quadruped Glute Kickback'),
    ExBib('Afundo lateral com alcance', 'Lateral Lunge with Reach'),
    ExBib('Agachamento profundo com abertura (pry)', 'Deep Squat Pry'),
    ExBib('Adução de quadril na polia', 'Cable Hip Adduction'),
    ExBib('Alongamento do sapo (rocking frog)', 'Rocking Frog Stretch'),
    ExBib('Liberação de adutores com rolo', 'Adductor Foam Rolling'),
    ExBib('Abdução de quadril na polia', 'Cable Hip Abduction'),
  ],
  'Panturrilha': [
    ExBib('Panturrilha em Pé', 'Standing Calf Raises'),
    ExBib('Panturrilha Sentado', 'Seated Calf Raise'),
    ExBib('Panturrilha no Leg Press', 'Calf Press On The Leg Press Machine'),
    ExBib('Panturrilha em Pé (Peso do Corpo)', 'Standing Calf Raises'),
    ExBib('Panturrilha sentado com halteres', 'Seated Dumbbell Calf Raise'),
    ExBib('Panturrilha no burro (donkey)', 'Donkey Calf Raise'),
    ExBib('Elevação de ponta de pé no leg 45°', '45-Degree Toe Raise'),
    ExBib('Mobilização de tornozelo (joelho à frente)',
        'Knee-Break Ankle Mobilization'),
    ExBib('Liberação de tibial com rolo', 'Anterior Calf Foam Rolling'),
  ],
  'Abdômen': [
    ExBib('Abdominal Crunch', 'Crunches'),
    ExBib('Abdominal na Polia', 'Cable Crunch'),
    ExBib('Elevação de Pernas na Barra', 'Hanging Leg Raise'),
    ExBib('Elevação de Pernas Deitado', 'Flat Bench Lying Leg Raise'),
    ExBib('Abdominal Bicicleta', 'Air Bike'),
    ExBib('Prancha', 'Plank'),
    ExBib('Prancha Lateral', 'Side Bridge'),
    ExBib('Roda Abdominal', 'Ab Roller'),
    ExBib('Abdominal completo (sit-up)', 'Sit-Up'),
    ExBib('Dead bug (inseto morto)', 'Dead Bug'),
    ExBib('Elevação na polia ajoelhado', 'Kneeling Cable Lift'),
    ExBib('Corte na polia ajoelhado (wood chop)', 'Kneeling Cable Chop'),
    ExBib('Elevação na polia com base dividida', 'Split-Stance Cable Lift'),
    ExBib('Prancha lateral com queda de quadril', 'Side Plank with Hip Dip'),
    ExBib('Flexão lateral com halter', 'Dumbbell Side Bend'),
    ExBib('Wood chop baixo na polia', 'Low Cable Wood Chop'),
  ],
  'Antebraço': [
    ExBib('Rosca de Punho', 'Palms-Up Barbell Wrist Curl Over A Bench'),
    ExBib('Rosca Inversa', 'Reverse Barbell Curl'),
    ExBib('Caminhada segurando anilha (pinça)', 'Plate Pinch Carry'),
    ExBib('Caminhada do fazendeiro com halteres', 'Dumbbell Farmer\'s Carry'),
    ExBib('Rosca de punho inversa com barra', 'Reverse Barbell Wrist Curl'),
  ],
  'Calistenia': [
    ExBib('Flexão de Braço', 'Pushups'),
    ExBib('Flexão Inclinada (mãos elevadas)', 'Incline Push-Up'),
    ExBib('Flexão Declinada (pés elevados)', 'Decline Push-Up'),
    ExBib('Flexão Diamante', 'Push-Ups - Close Triceps Position'),
    ExBib('Barra Fixa', 'Pullups'),
    ExBib('Barra Fixa Supinada', 'Chin-Up'),
    ExBib('Remada Invertida', 'Inverted Row'),
    ExBib('Paralelas (Dips)', 'Dips - Chest Version'),
    ExBib('Mergulho no Banco', 'Bench Dips'),
    ExBib('Agachamento Livre (peso do corpo)', 'Bodyweight Squat'),
    ExBib('Agachamento com Salto', 'Freehand Jump Squat'),
    ExBib('Afundo Caminhando (peso do corpo)', 'Bodyweight Walking Lunge'),
    ExBib('Agachamento Pistol', 'Single Leg Squat'),
    ExBib('Parada de Mão com Flexão', 'Handstand Push-Ups'),
    ExBib('Elevação de Pernas na Barra', 'Hanging Leg Raise'),
    ExBib('Prancha', 'Plank'),
    ExBib('Mountain Climber', 'Mountain Climbers'),
    ExBib('Burpee', 'Burpee'),
    ExBib('Polichinelo', 'Jumping Jacks'),
  ],
  'Cardio': [
    ExBib('Esteira', 'Running, Treadmill'),
    ExBib('Bicicleta Ergométrica', 'Bicycling, Stationary'),
    ExBib('Elíptico', 'Elliptical Trainer'),
    ExBib('Remo Ergômetro', 'Rowing, Stationary'),
    ExBib('Pular Corda', 'Rope Jumping'),
    ExBib('Corrida Leve', 'Jogging, Treadmill'),
    ExBib('Tiros (Corrida Intervalada)', 'Running, Treadmill'),
    ExBib('Caminhada na Esteira', 'Walking, Treadmill'),
    ExBib('Thruster com barra', 'Barbell Thruster'),
  ],
  // Mobilidade e recuperação (vídeos CC0): alongamentos, mobilizações e
  // liberações com rolo/bolinha. Não mapeiam para uma parte do corpo na
  // figura interativa — aparecem nos chips de grupo e na busca.
  'Mobilidade': [
    ExBib('Caminhada do berço (cradle walk)', 'Cradle Walk'),
    ExBib('Círculos de hidrante (fire hydrant)', 'Fire Hydrant Circles'),
    ExBib('Mobilização de cápsula do quadril ajoelhado',
        'Kneeling Hip Capsule Mobilization'),
    ExBib('Cradle walk para afundo', 'Cradle Walk to Forward Lunge'),
    ExBib('Liberação de flexores do quadril com rolo',
        'Hip Flexor Foam Rolling'),
    ExBib('Liberação de flexores do quadril com bolinha',
        'Hip Flexor Lacrosse Ball Release'),
    ExBib('Liberação de banda iliotibial com rolo', 'IT Band Foam Rolling'),
    ExBib('Liberação do pescoço com rolo', 'Neck Release'),
    ExBib('Liberação da palma com bolinha', 'Palm Release'),
    ExBib('Liberação da fáscia plantar com bolinha',
        'Plantar Fascia Release'),
    ExBib('Mobilização torácica no banco', 'Bench T-Spine Mobilization'),
    ExBib('Rotação torácica em quatro apoios',
        'Quadruped Thoracic Rotation'),
    ExBib('Liberação da coluna torácica com rolo',
        'Thoracic Spine Foam Rolling'),
  ],
};

/// Procura o nome em inglês de um exercício da biblioteca pelo nome em português.
String? enPorNomePt(String nomePt) {
  final alvo = normalizar(nomePt);
  for (final lista in kBiblioteca.values) {
    for (final e in lista) {
      if (normalizar(e.nome) == alvo) return e.en;
    }
  }
  return null;
}

/// Vídeos de demonstração dos exercícios (namnq/workout-free-videos, CC0).
/// Clipes curtos em loop, sem áudio, servidos pelo jsDelivr com a tag pinada
/// (v2.2.0) para os arquivos nunca mudarem. Chave = nome em português
/// normalizado (sem acento, minúsculas); valor = slug do vídeo.
/// Fonte dos nomes PT: videos-exercicios-mapeamento.md (tradução manual).
const String _kBaseVideo =
    'https://cdn.jsdelivr.net/gh/namnq/workout-free-videos@v2.2.0/media/video/';

const Map<String, String> kVideoSlug = {
  // Exercícios que já existiam no app (72) + fundidos (6):
  'supino reto com barra': 'barbell-bench-press',
  'supino reto com halteres': 'dumbbell-bench-press',
  'supino inclinado com barra': 'incline-bench-press',
  'supino inclinado com halteres': 'incline-dumbbell-bench-press',
  'crucifixo reto com halteres': 'dumbbell-flys',
  'crossover na polia': 'cable-crossovers-bent-over',
  'peck deck voador': 'pec-dec',
  'flexao de braco': 'push-up',
  'pullover com halter': 'lying-cable-pullover',
  'puxada frontal pulldown': 'lat-pull-down',
  'puxada fechada': 'reverse-grip-lat-pull-down',
  'barra fixa': 'wide-grip-pull-up',
  'barra fixa supinada': 'chin-up',
  'remada curvada com barra': 'bent-over-row',
  'remada unilateral com halter': 'tripod-dumbbell-row',
  'remada sentada na polia': 'seated-cable-row',
  'remada cavalinho': 'machine-t-bar-row',
  'pulldown com bracos estendidos': 'straight-arm-lat-pull-down',
  'levantamento terra': 'deadlifts',
  'hiperextensao lombar': 'hyperextension',
  'superman': 'superman',
  'desenvolvimento com barra': 'military-press',
  'desenvolvimento com halteres': 'seated-dumbbell-press',
  'desenvolvimento arnold': 'seated-arnold-press',
  'elevacao lateral': 'dumbbell-lateral-raise',
  'elevacao frontal': 'dumbbell-front-raise',
  'crucifixo inverso com halteres': 'bent-over-dumbbell-reverse-fly',
  'crucifixo inverso na maquina': 'machine-reverse-fly',
  'remada alta': 'barbell-upright-row',
  'face pull': 'cable-face-pull',
  'encolhimento com barra': 'barbell-shrug',
  'encolhimento com halteres': 'dumbbell-shrug',
  'rosca direta com barra': 'standing-barbell-curl',
  'rosca alternada com halteres': 'alternating-standing-dumbbell-curl',
  'rosca martelo': 'standing-hammer-curl',
  'rosca scott': 'ez-bar-preacher-curl',
  'rosca concentrada': 'concentration-curl',
  'rosca na polia': 'cable-curl',
  'rosca inclinada com halteres': 'incline-dumbbell-curl',
  'triceps pulley com barra': 'cable-tricep-extension-with-v-bar',
  'triceps testa': 'ez-bar-skullcrusher',
  'triceps frances com halter': 'two-arm-dumbbell-extension',
  'triceps coice': 'tricep-kickback',
  'mergulho no banco': 'tricep-bench-dip',
  'paralelas mergulho': 'weighted-tricep-dips',
  'supino fechado': 'close-grip-bench-press',
  'agachamento livre': 'barbell-back-squat',
  'agachamento frontal': 'front-squat',
  'agachamento goblet': 'dumbbell-goblet-squat',
  'hack squat': 'machine-hack-squat',
  'leg press 45': 'leg-press',
  'cadeira extensora': 'leg-extension',
  'afundo com halteres': 'dumbbell-walking-lunge',
  'agachamento bulgaro': 'bulgarian-split-squat',
  'mesa flexora': 'leg-curl',
  'cadeira flexora': 'seated-leg-curl',
  'stiff com barra': 'stiff-leg-deadlift',
  'levantamento terra romeno': 'dumbbell-romanian-deadlift',
  'bom dia': 'good-mornings',
  'elevacao pelvica com barra': 'barbell-hip-thrust',
  'ponte de gluteos': 'bodyweight-glute-bridge',
  'gluteo na polia coice': 'cable-glute-kickback',
  'cadeira abdutora': 'hip-abduction-machine',
  'cadeira adutora': 'hip-adduction-machine',
  'panturrilha em pe': 'standing-machine-calf-raise',
  'panturrilha sentado': 'seated-calf-raise',
  'panturrilha no leg press': '45-degree-leg-press-calf-raise',
  'panturrilha em pe peso do corpo': 'bodyweight-standing-calf-raise',
  'abdominal crunch': 'weighted-crunch',
  'abdominal na polia': 'cable-crunch',
  'elevacao de pernas deitado': 'lying-floor-leg-raise',
  'roda abdominal': 'abdominal-barbell-rollouts',
  'rosca de punho': 'seated-barbell-wrist-curl',
  'rosca inversa': 'reverse-grip-barbell-curl',
  'paralelas dips': 'chest-dip',
  'agachamento com salto': 'bodyweight-jump-squat',
  'remo ergometro': 'concept-2-rowing-machine',
  'remada invertida': 'high-inverted-row',
  // Exercícios novos da biblioteca (56) + variantes adicionadas (4):
  'supino com halteres na bola': 'exercise-ball-dumbbell-bench-press',
  'crucifixo inverso inclinado com halteres':
      'dumbbell-reverse-fly-on-incline-bench',
  'rotacao externa na polia': 'cable-external-rotation',
  'rotacao interna na polia': 'cable-internal-rotation',
  'rotacao externa com halter apoiado no banco':
      'bench-supported-dumbbell-external-rotation',
  'encolhimento na polia': 'cable-shrug',
  'encolhimento na maquina': 'machine-shrug',
  'encolhimento com barra atras do corpo': 'behind-the-back-barbell-shrug',
  'triceps na polia unilateral': 'one-arm-cable-extension',
  'rosca martelo no banco scott': 'dumbbell-hammer-preacher-curl',
  'caminhada segurando anilha pinca': 'plate-pinch-carry',
  'caminhada do fazendeiro com halteres': 'farmers-walk',
  'rosca de punho inversa com barra': 'reverse-barbell-wrist-curl',
  'remada com halteres com apoio no peito': 'chest-supported-dumbbell-row',
  'remada sentada na maquina': 'machine-row',
  'remada alta sentada na polia': 'seated-high-cable-row',
  'remada pendlay': 'pendlay-row',
  'remada curvada com halteres': 'bent-over-dumbbell-row',
  'levantamento terra no smith': 'smith-machine-deadlift',
  'rotacao de quadril 90 90': '90-90-hip-crossover',
  'rolamento para v sit': 'rollover-into-v-sits',
  'abdominal completo sit up': 'sit-up',
  'dead bug inseto morto': 'dead-bug',
  'elevacao na polia ajoelhado': 'tall-kneeling-cable-lift',
  'corte na polia ajoelhado wood chop': 'tall-kneeling-cable-chop',
  'elevacao na polia com base dividida': 'split-stance-cable-lift',
  'prancha lateral com queda de quadril': 'side-plank-with-hip-dip',
  'flexao lateral com halter': 'dumbbell-side-bends',
  'wood chop baixo na polia': 'low-wood-chop',
  'afundo curtsey reverencia': 'curtsy-lunge',
  'coice de gluteo em quatro apoios': 'glute-kick-back',
  'afundo lateral com alcance': 'alternating-lateral-lunge-with-overhead-reach',
  'agachamento profundo com abertura pry': 'deep-squat-prying',
  'aducao de quadril na polia': 'cable-hip-adduction',
  'alongamento do sapo rocking frog': 'rocking-frog-stretch',
  'liberacao de adutores com rolo': 'adductor-foam-rolling',
  'abducao de quadril na polia': 'cable-hip-abduction',
  'agachamento na parede com bola': 'exercise-ball-wall-squat',
  'flexao de pernas na bola': 'exercise-ball-leg-curl',
  'flexao nordica': 'nordic-hamstring-curl',
  'elevacao gluteo isquiotibial ghr': 'glute-ham-raise',
  'panturrilha sentado com halteres': 'seated-dumbbell-calf-raise',
  'panturrilha no burro donkey': 'donkey-calf-raise',
  'elevacao de ponta de pe no leg 45': '45-degree-toe-raise',
  'mobilizacao de tornozelo joelho a frente':
      'knee-break-ankle-mobilization',
  'liberacao de tibial com rolo': 'foam-rolling-anterior-calf',
  'caminhada do berco cradle walk': 'cradle-walk',
  'circulos de hidrante fire hydrant': 'fire-hydrant-circles',
  'mobilizacao de capsula do quadril ajoelhado':
      'kneeling-posterior-hip-capsule-mobilization',
  'cradle walk para afundo': 'cradle-walk-to-forward-lunge',
  'liberacao de flexores do quadril com rolo': 'foam-rolling-hip-flexor',
  'liberacao de flexores do quadril com bolinha':
      'hip-flexor-lacrosse-ball',
  'liberacao de banda iliotibial com rolo': 'it-band-foam-rolling',
  'liberacao do pescoco com rolo': 'neck-tiger-tail',
  'liberacao da palma com bolinha': 'palmar-fascia-lacrosse-ball',
  'liberacao da fascia plantar com bolinha': 'plantar-fascia-lacrosse-ball',
  'mobilizacao toracica no banco': 'bench-t-spine-mobilization',
  'rotacao toracica em quatro apoios': 'quadruped-extension-rotation',
  'liberacao da coluna toracica com rolo': 'foam-rolling-thoracic-spine',
  'thruster com barra': 'barbell-thruster',
};

/// Slug do vídeo de demonstração de um exercício, ou null quando não há
/// vídeo para ele (neste caso a tela mostra a imagem animada de sempre).
String? videoSlugPara(Exercicio ex) => kVideoSlug[normalizar(ex.nome)];

/// Exercícios da biblioteca que não precisam de equipamento (peso do corpo).
const Set<String> kSemEquipamento = {
  'Flexão de Braço',
  'Flexão Fechada',
  'Flexão Diamante',
  'Flexão com Pés Elevados',
  'Flexão Pike',
  'Agachamento (Peso do Corpo)',
  'Afundo (Peso do Corpo)',
  'Agachamento Pistol',
  'Prancha',
  'Prancha Lateral',
  'Escalador (Mountain Climber)',
  'Burpee',
  'Polichinelo',
  'Superman',
  'Ponte de Glúteos',
  'Ponte Unilateral',
  'Abdominal Crunch',
  'Abdominal Bicicleta',
  'Elevação de Pernas Deitado',
  'Mergulho no Banco',
  'Panturrilha em Pé (Peso do Corpo)',
  'Caminhada',
  'Corrida Leve',
  'Tiros (Corrida Intervalada)',
  // Novos (peso do corpo, sem equipamento):
  'Rotação de quadril 90/90',
  'Rolamento para V-sit',
  'Abdominal completo (sit-up)',
  'Dead bug (inseto morto)',
  'Afundo curtsey (reverência)',
  'Flexão nórdica',
  'Afundo lateral com alcance',
  'Agachamento profundo com abertura (pry)',
  'Alongamento do sapo (rocking frog)',
  'Caminhada do berço (cradle walk)',
  'Círculos de hidrante (fire hydrant)',
  'Mobilização de cápsula do quadril ajoelhado',
  'Cradle walk para afundo',
  'Rotação torácica em quatro apoios',
  'Coice de glúteo em quatro apoios',
  'Prancha lateral com queda de quadril',
};

final Set<String> _semEquipamentoNorm = kSemEquipamento.map(normalizar).toSet();

bool ehSemEquipamento(String nomePt) =>
    _semEquipamentoNorm.contains(normalizar(nomePt));

/// Grupo da biblioteca a que um exercício (pelo nome em português) pertence.
String? grupoDe(String nomePt) {
  final alvo = normalizar(nomePt);
  for (final entrada in kBiblioteca.entries) {
    for (final e in entrada.value) {
      if (normalizar(e.nome) == alvo) return entrada.key;
    }
  }
  return null;
}

const String kGroqModeloPadrao = 'qwen/qwen3.8-27b';

/// Chave da Groq embutida na hora de gerar o APK (segredo GROQ_API_KEY do GitHub).
/// Fica vazia se o segredo não existir.
const String kGroqEmbutida = String.fromEnvironment('GROQ_KEY');

/// Chaves do SharedPreferences incluídas no backup em arquivo.
/// Atenção: toda chave nova de dados do usuário precisa entrar aqui, senão
/// o backup em arquivo perde esses dados em silêncio.
const List<String> kChavesBackupArquivo = [
  'programas_v3',
  'historico_v2',
  'sessao_ativa',
  'perfil_v1',
  'equipamentos_v1',
  'pesagens_v1',
  'medidas_v1',
  'fotos_v1',
  'recomendacao_dias',
  'recomendacao_min',
];

/// Backup em arquivo (Configurações > Exportar/Importar backup).
/// Formato v1: metadados + o conteúdo bruto das chaves do SharedPreferences.
/// [json] é o texto completo do arquivo; [dados] é o conteúdo bruto por chave.
class BackupArquivo {
  final String json;
  final String? versaoApp;
  final DateTime? exportadoEm;
  final int nProgramas;
  final int nDias;
  final int nHistorico;
  final int nPesagens;
  final int nMedidas;
  final int nFotos;
  final bool temPerfil;
  final bool temEquipamentos;
  final bool temSessao;
  final bool temPesagens;
  final bool temMedidas;
  final bool temFotos;
  final Map<String, String> dados;

  const BackupArquivo({
    required this.json,
    required this.dados,
    this.versaoApp,
    this.exportadoEm,
    this.nProgramas = 0,
    this.nDias = 0,
    this.nHistorico = 0,
    this.nPesagens = 0,
    this.nMedidas = 0,
    this.nFotos = 0,
    this.temPerfil = false,
    this.temEquipamentos = false,
    this.temSessao = false,
    this.temPesagens = false,
    this.temMedidas = false,
    this.temFotos = false,
  });

  /// Conta programas/dias/histórico/pesagens/medidas/fotos a partir do
  /// conteúdo bruto. Não lança: um valor corrompido aqui só zera a contagem
  /// (a validação rejeita depois).
  factory BackupArquivo.deDados({
    required String json,
    required Map<String, String> dados,
    String? versaoApp,
    DateTime? exportadoEm,
  }) {
    var nProg = 0, nDias = 0, nHist = 0, nPes = 0, nMed = 0, nFot = 0;
    try {
      final lista = jsonDecode(dados['programas_v3'] ?? '[]') as List;
      nProg = lista.length;
      for (final p in lista) {
        final dias = (p as Map)['dias'];
        if (dias is List) nDias += dias.length;
      }
    } catch (_) {}
    try {
      nHist = (jsonDecode(dados['historico_v2'] ?? '[]') as List).length;
    } catch (_) {}
    try {
      nPes = (jsonDecode(dados['pesagens_v1'] ?? '[]') as List).length;
    } catch (_) {}
    try {
      nMed = (jsonDecode(dados['medidas_v1'] ?? '[]') as List).length;
    } catch (_) {}
    try {
      nFot = (jsonDecode(dados['fotos_v1'] ?? '[]') as List).length;
    } catch (_) {}
    return BackupArquivo(
      json: json,
      dados: Map<String, String>.from(dados),
      versaoApp: versaoApp,
      exportadoEm: exportadoEm,
      nProgramas: nProg,
      nDias: nDias,
      nHistorico: nHist,
      nPesagens: nPes,
      nMedidas: nMed,
      nFotos: nFot,
      temPerfil: dados.containsKey('perfil_v1'),
      temEquipamentos: dados.containsKey('equipamentos_v1'),
      temSessao: dados.containsKey('sessao_ativa'),
      temPesagens: dados.containsKey('pesagens_v1'),
      temMedidas: dados.containsKey('medidas_v1'),
      temFotos: dados.containsKey('fotos_v1'),
    );
  }

  /// Resumo curto para os avisos e a confirmação de importação.
  String get resumo {
    final partes = <String>[
      '$nProgramas programa(s)',
      '$nDias dia(s)',
      '$nHistorico sessão(ões) no histórico',
    ];
    if (temPerfil) partes.add('perfil');
    if (temEquipamentos) partes.add('equipamentos');
    if (temSessao) partes.add('sessão em andamento');
    if (nPesagens > 0) partes.add('$nPesagens pesagem(ns)');
    if (nMedidas > 0) partes.add('$nMedidas medida(s)');
    if (nFotos > 0) partes.add('$nFotos foto(s)');
    return partes.join(', ');
  }

  /// Texto da confirmação antes de importar: o que vem no arquivo, o aviso
  /// de substituição e o caminho para desfazer.
  String get textoConfirmacao {
    final quando =
        exportadoEm == null ? 'data desconhecida' : fmtData(exportadoEm!.toIso8601String());
    final versao = versaoApp == null ? '' : ' (app $versaoApp)';
    var texto =
        'Backup de $quando$versao:\n$resumo.\n\nIsso substitui seus treinos e histórico atuais. O backup automático guarda os dados de agora — dá para desfazer em "Restaurar backup automático".';
    if (temFotos) {
      texto +=
          '\n\nAs fotos em si não vão no arquivo — só a lista delas. Se o app for reinstalado, os arquivos das fotos precisam ser adicionados de novo; pesagens e medidas são restauradas.';
    }
    return texto;
  }
}

class AppState extends ChangeNotifier {
  List<Programa> programas = [];
  List<Sessao> historico = [];

  // Provedor único: Groq (a chave vem embutida no build). O Gemini foi
  // removido na v2.5.9 — não há mais tela de chave (item 6).
  String groqKey = '';
  String groqModelo = kGroqModeloPadrao;

  /// Liga/desliga o aviso de fim de descanso (notificação no celular e no relógio).
  bool avisosAtivos = true;

  /// Treino guiado em andamento: {treinoId, i, feitas: {indiceExercicio: series}, quando}.
  Map<String, dynamic>? sessaoAtiva;

  /// Perfil do aluno (opcional) e equipamentos marcados (opcional, vazio = sem filtro).
  PerfilUsuario perfil = PerfilUsuario.vazio();
  List<String> equipamentos = [];

  /// Preferência para a recomendação do catálogo (item 8): dias por semana
  /// e minutos por treino. Padrão 3 dias / 45 min.
  int diasDesejados = 3;
  int minutosDesejados = 45;

  /// Evolução (tudo local e opcional): pesagens, medidas e fotos.
  List<Pesagem> pesagens = [];
  List<Medida> medidas = [];
  List<FotoEvolucao> fotos = [];

  bool get groqEmbutida => kGroqEmbutida.isNotEmpty;
  String get groqKeyEfetiva => groqEmbutida ? kGroqEmbutida : groqKey;
  String get chaveAtiva => groqKeyEfetiva;
  String get nomeProvedor => 'Groq';

  /// Todos os dias de treino de todos os programas.
  Iterable<Treino> get todosTreinos => programas.expand((p) => p.dias);

  Programa? programaDe(Treino t) {
    for (final p in programas) {
      for (final d in p.dias) {
        if (d.id == t.id) return p;
      }
    }
    return null;
  }

  Future<void> carregar() async {
    final p = await SharedPreferences.getInstance();
    groqKey = p.getString('groqKey') ?? '';
    avisosAtivos = p.getBool('avisos') ?? true;
    try {
      final sa = p.getString('sessao_ativa');
      if (sa != null) {
        sessaoAtiva = Map<String, dynamic>.from(jsonDecode(sa) as Map);
      }
    } catch (_) {}
    final salvoGroq = p.getString('groqModelo');
    // modelo antigo (aposentado) é trocado pelo padrão atual
    groqModelo = (salvoGroq == null || salvoGroq == 'qwen/qwen3.6-27b')
        ? kGroqModeloPadrao
        : salvoGroq;
    // Perfil e equipamentos (opcionais): erro de leitura não apaga nada.
    try {
      final pj = p.getString('perfil_v1');
      if (pj != null) {
        perfil = PerfilUsuario.fromJson(
            Map<String, dynamic>.from(jsonDecode(pj) as Map));
      }
    } catch (_) {}
    try {
      final eq = p.getString('equipamentos_v1');
      if (eq != null) {
        equipamentos =
            (jsonDecode(eq) as List).map((e) => '$e').toList();
      }
    } catch (_) {}
    // Preferência da recomendação do catálogo (item 8).
    diasDesejados = paraInt(
            p.getString('recomendacao_dias') ?? p.getInt('recomendacao_dias'),
            3)
        .clamp(1, 7);
    minutosDesejados = paraInt(
            p.getString('recomendacao_min') ?? p.getInt('recomendacao_min'),
            45)
        .clamp(15, 120);
    // Evolução (pesagens, medidas, fotos): erro de leitura não apaga nada.
    try {
      final pe = p.getString('pesagens_v1');
      if (pe != null) {
        pesagens = (jsonDecode(pe) as List)
            .map((e) => Pesagem.fromJson(Map<String, dynamic>.from(e as Map)))
            .where((x) => x.peso > 0 && x.data.isNotEmpty)
            .toList()
          ..sort((a, b) => a.data.compareTo(b.data));
      }
    } catch (_) {}
    try {
      final me = p.getString('medidas_v1');
      if (me != null) {
        medidas = (jsonDecode(me) as List)
            .map((e) => Medida.fromJson(Map<String, dynamic>.from(e as Map)))
            .where((x) => x.temAlguma && x.data.isNotEmpty)
            .toList()
          ..sort((a, b) => a.data.compareTo(b.data));
      }
    } catch (_) {}
    try {
      final fo = p.getString('fotos_v1');
      if (fo != null) {
        fotos = (jsonDecode(fo) as List)
            .map((e) =>
                FotoEvolucao.fromJson(Map<String, dynamic>.from(e as Map)))
            .where((x) => x.arquivo.isNotEmpty && x.data.isNotEmpty)
            .toList()
          ..sort((a, b) => a.data.compareTo(b.data));
      }
    } catch (_) {}
    // Programas: decodifica o principal; se CORROMPIDO (exceção), tenta o
    // backup automático antes de começar vazio. Uma lista vazia válida ('[]',
    // ex.: usuário excluiu tudo) NÃO restaura o backup.
    List<Programa>? prog;
    final progTexto = p.getString('programas_v3');
    if (progTexto != null) {
      try {
        prog = (jsonDecode(progTexto) as List)
            .map((e) => Programa.fromJson(Map<String, dynamic>.from(e as Map)))
            .toList();
      } catch (_) {
        prog = null; // corrompido -> tenta o backup abaixo
      }
    }
    if (prog == null && progTexto != null) {
      final bak = p.getString('programas_v3_backup');
      if (bak != null) {
        try {
          prog = (jsonDecode(bak) as List)
              .map((e) =>
                  Programa.fromJson(Map<String, dynamic>.from(e as Map)))
              .toList();
        } catch (_) {}
      }
    }
    if (prog != null) {
      programas = prog;
    } else if (progTexto == null) {
      // migração: lista antiga de dias vira um único treino
      try {
        final antigo = p.getString('treinos_v2');
        if (antigo != null) {
          final dias = (jsonDecode(antigo) as List)
              .map((e) => Treino.fromJson(Map<String, dynamic>.from(e as Map)))
              .toList();
          if (dias.isNotEmpty) {
            programas = [Programa(id: novoId(), nome: 'Meu treino', dias: dias)];
          }
        }
      } catch (_) {}
    }
    // Histórico: mesmo esquema (principal -> backup -> vazio).
    List<Sessao>? hist;
    final histTexto = p.getString('historico_v2');
    if (histTexto != null) {
      try {
        hist = (jsonDecode(histTexto) as List)
            .map((e) => Sessao.fromJson(Map<String, dynamic>.from(e as Map)))
            .toList();
      } catch (_) {
        hist = null;
      }
    }
    if (hist == null && histTexto != null) {
      final bak = p.getString('historico_v2_backup');
      if (bak != null) {
        try {
          hist = (jsonDecode(bak) as List)
              .map((e) => Sessao.fromJson(Map<String, dynamic>.from(e as Map)))
              .toList();
        } catch (_) {}
      }
    }
    if (hist != null) historico = hist;
    notifyListeners();
  }

  Future<void> salvar({bool preservarBackup = false}) async {
    final p = await SharedPreferences.getInstance();
    final progJson =
        jsonEncode(programas.map((x) => x.toJson()).toList());
    final histJson =
        jsonEncode(historico.map((s) => s.toJson()).toList());
    if (!preservarBackup) {
      // Rotaciona o backup: o dado principal atual (se válido e não vazio)
      // vira o backup antes de ser substituído. Assim, apagar tudo de
      // propósito não destrói o backup, e um dado novo vazio nunca o sobrescreve.
      final antigoProg = p.getString('programas_v3');
      if (antigoProg != null) {
        try {
          final dec = jsonDecode(antigoProg);
          if (dec is List && dec.isNotEmpty) {
            await p.setString('programas_v3_backup', antigoProg);
          }
        } catch (_) {}
      }
      final antigoHist = p.getString('historico_v2');
      if (antigoHist != null) {
        try {
          final dec = jsonDecode(antigoHist);
          if (dec is List && dec.isNotEmpty) {
            await p.setString('historico_v2_backup', antigoHist);
          }
        } catch (_) {}
      }
      // Primeira cópia de segurança: se ainda não há backup, guarda o novo.
      if (p.getString('programas_v3_backup') == null && programas.isNotEmpty) {
        await p.setString('programas_v3_backup', progJson);
      }
      if (p.getString('historico_v2_backup') == null && historico.isNotEmpty) {
        await p.setString('historico_v2_backup', histJson);
      }
    }
    await p.setString('programas_v3', progJson);
    await p.setString('historico_v2', histJson);
    notifyListeners();
  }

  /// Descrição do backup automático (para a tela de Configurações).
  Future<String> infoBackup() async {
    final p = await SharedPreferences.getInstance();
    int nProg = 0, nDias = 0, nHist = 0;
    try {
      final bak = p.getString('programas_v3_backup');
      if (bak != null) {
        final lista = (jsonDecode(bak) as List)
            .map((e) => Programa.fromJson(Map<String, dynamic>.from(e as Map)))
            .toList();
        nProg = lista.length;
        nDias = lista.fold<int>(0, (a, pr) => a + pr.dias.length);
      }
    } catch (_) {}
    try {
      final bak = p.getString('historico_v2_backup');
      if (bak != null) {
        nHist = (jsonDecode(bak) as List).length;
      }
    } catch (_) {}
    if (nProg == 0 && nHist == 0) {
      return 'Nenhum backup automático ainda. Ele é criado sozinho sempre que você salva um treino.';
    }
    return 'Backup automático: $nProg treino(s), $nDias dia(s), $nHist sessão(ões) no histórico.';
  }

  Future<bool> temBackupAutomatico() async {
    final p = await SharedPreferences.getInstance();
    return p.getString('programas_v3_backup') != null ||
        p.getString('historico_v2_backup') != null;
  }

  /// Restaura programas/histórico do backup automático, sem destruir o backup.
  Future<bool> restaurarBackupAutomatico() async {
    final p = await SharedPreferences.getInstance();
    var ok = false;
    try {
      final bak = p.getString('programas_v3_backup');
      if (bak != null) {
        programas = (jsonDecode(bak) as List)
            .map((e) => Programa.fromJson(Map<String, dynamic>.from(e as Map)))
            .toList();
        ok = true;
      }
    } catch (_) {}
    try {
      final bak = p.getString('historico_v2_backup');
      if (bak != null) {
        historico = (jsonDecode(bak) as List)
            .map((e) => Sessao.fromJson(Map<String, dynamic>.from(e as Map)))
            .toList();
        ok = true;
      }
    } catch (_) {}
    if (ok) await salvar(preservarBackup: true);
    return ok;
  }

  Future<void> salvarPerfil(PerfilUsuario novo) async {
    perfil = novo;
    final p = await SharedPreferences.getInstance();
    await p.setString('perfil_v1', jsonEncode(novo.toJson()));
    notifyListeners();
  }

  Future<void> salvarEquipamentos(List<String> novos) async {
    equipamentos = List.of(novos);
    final p = await SharedPreferences.getInstance();
    await p.setString('equipamentos_v1', jsonEncode(novos));
    notifyListeners();
  }

  // ---------- Evolução ----------

  /// Salva pesagens, medidas e fotos (chaves próprias, fora do backup
  /// automático de programas/histórico).
  Future<void> salvarEvolucao() async {
    final p = await SharedPreferences.getInstance();
    await p.setString(
        'pesagens_v1', jsonEncode(pesagens.map((x) => x.toJson()).toList()));
    await p.setString(
        'medidas_v1', jsonEncode(medidas.map((x) => x.toJson()).toList()));
    await p.setString(
        'fotos_v1', jsonEncode(fotos.map((x) => x.toJson()).toList()));
    notifyListeners();
  }

  /// Registra a pesagem de hoje (substitui a pesagem do mesmo dia, se houver)
  /// e mantém o peso do perfil sincronizado (a IA usa esse campo).
  Future<void> registrarPesagem(double peso) async {
    final hoje = DateTime.now();
    final dia = DateTime(hoje.year, hoje.month, hoje.day);
    pesagens.removeWhere((x) {
      final d = DateTime.tryParse(x.data);
      return d != null &&
          d.year == dia.year &&
          d.month == dia.month &&
          d.day == dia.day;
    });
    pesagens.add(Pesagem(data: hoje.toIso8601String(), peso: peso));
    pesagens.sort((a, b) => a.data.compareTo(b.data));
    perfil = PerfilUsuario(
      alturaCm: perfil.alturaCm,
      pesoKg: peso,
      sexo: perfil.sexo,
      idade: perfil.idade,
      objetivo: perfil.objetivo,
      nivel: perfil.nivel,
    );
    final p = await SharedPreferences.getInstance();
    await p.setString('perfil_v1', jsonEncode(perfil.toJson()));
    await salvarEvolucao();
  }

  Future<void> removerPesagem(Pesagem x) async {
    pesagens.remove(x);
    await salvarEvolucao();
  }

  Future<void> adicionarMedida(Medida m) async {
    medidas.add(m);
    medidas.sort((a, b) => a.data.compareTo(b.data));
    await salvarEvolucao();
  }

  Future<void> removerMedida(Medida m) async {
    medidas.remove(m);
    await salvarEvolucao();
  }

  /// Última pesagem registrada em (ou antes de) uma data. null se não há.
  double? pesoNaData(String iso) {
    final alvo = DateTime.tryParse(iso);
    if (alvo == null) return null;
    double? peso;
    for (final p in pesagens) {
      final d = DateTime.tryParse(p.data);
      if (d != null && !d.isAfter(alvo)) peso = p.peso;
    }
    return peso;
  }

  /// Melhor carga já registrada no histórico para um exercício (pelo nome).
  /// null se o exercício nunca foi feito com carga.
  double? melhorCarga(String nome) {
    final alvo = nome.toLowerCase().trim();
    double? melhor;
    for (final s in historico) {
      for (final item in s.itens) {
        if (item.nome.toLowerCase().trim() == alvo && item.carga > 0) {
          if (melhor == null || item.carga > melhor) melhor = item.carga;
        }
      }
    }
    return melhor;
  }

  /// Recordes batidos por uma sessão NOVA: compara cada item com o melhor
  /// anterior no histórico. Chamar ANTES de adicionar a sessão ao histórico.
  List<Recorde> detectarRecordes(List<SessaoItem> itens) {
    final out = <Recorde>[];
    final vistos = <String>{};
    for (final item in itens) {
      final chave = item.nome.toLowerCase().trim();
      if (chave.isEmpty || item.carga <= 0 || vistos.contains(chave)) {
        continue;
      }
      vistos.add(chave);
      final anterior = melhorCarga(item.nome);
      if (anterior == null || item.carga > anterior) {
        out.add(Recorde(
            nome: item.nome,
            cargaAnterior: anterior ?? 0,
            cargaNova: item.carga));
      }
    }
    return out;
  }

  /// Todos os recordes pessoais: melhor carga de cada exercício + a data.
  /// Calculado do histórico; nada é guardado em separado.
  List<({String nome, double carga, String data})> get recordes {
    final melhor = <String, double>{};
    final dataMelhor = <String, String>{};
    final nomes = <String, String>{};
    for (final s in historico) {
      for (final item in s.itens) {
        if (item.carga <= 0) continue;
        final chave = item.nome.toLowerCase().trim();
        nomes[chave] = item.nome;
        final atual = melhor[chave];
        if (atual == null || item.carga > atual) {
          melhor[chave] = item.carga;
          dataMelhor[chave] = s.data;
        }
      }
    }
    final lista = melhor.keys
        .map((k) => (nome: nomes[k]!, carga: melhor[k]!, data: dataMelhor[k]!))
        .toList()
      ..sort((a, b) => a.nome.toLowerCase().compareTo(b.nome.toLowerCase()));
    return lista;
  }

  /// Melhor carga por dia para um exercício (para o gráfico): lista ordenada
  /// de (dia, carga máxima do dia).
  List<MapEntry<DateTime, double>> serieCargaPorDia(String nome) {
    final alvo = nome.toLowerCase().trim();
    final porDia = <String, double>{};
    for (final s in historico) {
      final d = DateTime.tryParse(s.data);
      if (d == null) continue;
      final dia = DateTime(d.year, d.month, d.day);
      for (final item in s.itens) {
        if (item.nome.toLowerCase().trim() == alvo && item.carga > 0) {
          final chave = dia.toIso8601String();
          final atual = porDia[chave];
          if (atual == null || item.carga > atual) porDia[chave] = item.carga;
        }
      }
    }
    final lista = porDia.entries
        .map((e) => MapEntry(DateTime.parse(e.key), e.value))
        .toList()
      ..sort((a, b) => a.key.compareTo(b.key));
    return lista;
  }

  /// Sessões registradas nos últimos 30 dias.
  int get sessoesUltimos30Dias {
    final corte = DateTime.now().subtract(const Duration(days: 30));
    var n = 0;
    for (final s in historico) {
      final d = DateTime.tryParse(s.data);
      if (d != null && d.isAfter(corte)) n++;
    }
    return n;
  }

  /// Volume do mês (soma de carga × séries de cada item). As repetições não
  /// ficam no histórico, então o volume é carga × séries — e é rotulado assim
  /// na tela para não enganar ninguém.
  double volumeNoMes(DateTime mes) {
    var total = 0.0;
    for (final s in historico) {
      final d = DateTime.tryParse(s.data);
      if (d == null || d.year != mes.year || d.month != mes.month) continue;
      for (final item in s.itens) {
        total += item.carga * item.series;
      }
    }
    return total;
  }

  /// Pasta onde vivem as fotos de evolução (criada se não existir).
  Future<Directory> dirFotos() async {
    final base = await getApplicationDocumentsDirectory();
    final dir = Directory('${base.path}/fotos_evolucao');
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }

  Future<File> arquivoFoto(FotoEvolucao f) async {
    final dir = await dirFotos();
    return File('${dir.path}/${f.arquivo}');
  }

  /// true se o arquivo da foto ainda existe no aparelho (num backup
  /// importado após reinstalar, o registro existe mas o arquivo não).
  Future<bool> fotoExiste(FotoEvolucao f) async {
    try {
      return await (await arquivoFoto(f)).exists();
    } catch (_) {
      return false;
    }
  }

  Future<void> removerFoto(FotoEvolucao f) async {
    fotos.remove(f);
    await salvarEvolucao();
    try {
      final arq = await arquivoFoto(f);
      if (await arq.exists()) await arq.delete();
    } catch (_) {}
  }

  /// Salva só o modelo da Groq (a chave vem embutida no build; não há
  /// mais tela de chave desde a v2.5.9).
  Future<void> salvarConfig({required String modeloGroq}) async {
    final p = await SharedPreferences.getInstance();
    groqModelo = modeloGroq.isEmpty ? kGroqModeloPadrao : modeloGroq;
    await p.setString('groqModelo', groqModelo);
    notifyListeners();
  }

  Future<void> salvarAvisos(bool v) async {
    avisosAtivos = v;
    final p = await SharedPreferences.getInstance();
    await p.setBool('avisos', v);
    notifyListeners();
  }

  /// Salva a preferência da recomendação do catálogo (item 8). Guardada
  /// como texto para entrar no backup em arquivo, como as outras chaves.
  Future<void> salvarRecomendacao(int dias, int minutos) async {
    diasDesejados = dias.clamp(1, 7);
    minutosDesejados = minutos.clamp(15, 120);
    final p = await SharedPreferences.getInstance();
    await p.setString('recomendacao_dias', '$diasDesejados');
    await p.setString('recomendacao_min', '$minutosDesejados');
    notifyListeners();
  }

  Future<void> salvarSessaoAtiva(String treinoId, int i, Map<int, int> feitas) async {
    sessaoAtiva = {
      'treinoId': treinoId,
      'i': i,
      'feitas': feitas.map((k, v) => MapEntry('$k', v)),
      'quando': DateTime.now().toIso8601String(),
    };
    final p = await SharedPreferences.getInstance();
    await p.setString('sessao_ativa', jsonEncode(sessaoAtiva));
  }

  Future<void> limparSessaoAtiva() async {
    sessaoAtiva = null;
    final p = await SharedPreferences.getInstance();
    await p.remove('sessao_ativa');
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
        'versao': 3,
        'programas': programas.map((x) => x.toJson()).toList(),
        'historico': historico.map((s) => s.toJson()).toList(),
      });

  Future<void> importar(String texto) async {
    final m = jsonDecode(texto) as Map;
    List<Programa> novos;
    if (m['programas'] is List) {
      novos = (m['programas'] as List)
          .map((e) => Programa.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
    } else {
      final dias = (m['treinos'] as List)
          .map((e) => Treino.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
      novos = dias.isEmpty
          ? []
          : [Programa(id: novoId(), nome: 'Meu treino', dias: dias)];
    }
    final novoHistorico = ((m['historico'] as List?) ?? [])
        .map((e) => Sessao.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList();
    programas = novos;
    historico = novoHistorico;
    await salvar();
  }

  /// Gera o backup em arquivo (formato v1): metadados + conteúdo bruto das
  /// chaves. Só inclui a chave se ela existir — nunca falha por chave ausente.
  Future<BackupArquivo> exportarArquivo() async {
    final p = await SharedPreferences.getInstance();
    final dados = <String, String>{};
    for (final chave in kChavesBackupArquivo) {
      final v = p.getString(chave);
      if (v != null) dados[chave] = v;
    }
    final agora = DateTime.now();
    final doc = <String, dynamic>{
      'formatVersion': 1,
      'appVersion': kVersaoApp,
      'exportedAt': agora.toIso8601String(),
      ...dados,
    };
    return BackupArquivo.deDados(
      json: jsonEncode(doc),
      dados: dados,
      versaoApp: kVersaoApp,
      exportadoEm: agora,
    );
  }

  /// Valida um arquivo de backup ANTES de escrever qualquer coisa. Lança
  /// FormatException com mensagem para o usuário quando o arquivo é inválido.
  BackupArquivo validarBackupArquivo(String texto) {
    dynamic doc;
    try {
      doc = jsonDecode(texto);
    } catch (_) {
      throw const FormatException('O arquivo não é um JSON válido.');
    }
    if (doc is! Map) {
      throw const FormatException('O arquivo não é um backup válido.');
    }
    if (doc['formatVersion'] != 1) {
      if (doc['versao'] == 3) {
        throw const FormatException(
            'Esse é um backup antigo (texto copiado). Use "Restaurar backup" colando o texto.');
      }
      throw const FormatException(
          'Versão do arquivo não reconhecida. Use um arquivo gerado em "Exportar backup".');
    }
    final dados = <String, String>{};
    for (final chave in kChavesBackupArquivo) {
      final v = doc[chave];
      if (v == null) continue;
      if (v is! String) {
        throw FormatException('O campo "$chave" está inválido.');
      }
      try {
        jsonDecode(v);
      } catch (_) {
        throw FormatException('O campo "$chave" está corrompido.');
      }
      dados[chave] = v;
    }
    if (!dados.containsKey('programas_v3') &&
        !dados.containsKey('historico_v2')) {
      throw const FormatException('O arquivo não tem treinos nem histórico.');
    }
    // Validação profunda: o conteúdo precisa virar objetos válidos — um
    // JSON bem-formado mas com estrutura errada também é rejeitado aqui.
    try {
      if (dados.containsKey('programas_v3')) {
        (jsonDecode(dados['programas_v3']!) as List)
            .map((e) => Programa.fromJson(Map<String, dynamic>.from(e as Map)))
            .toList();
      }
      if (dados.containsKey('historico_v2')) {
        (jsonDecode(dados['historico_v2']!) as List)
            .map((e) => Sessao.fromJson(Map<String, dynamic>.from(e as Map)))
            .toList();
      }
      if (dados.containsKey('perfil_v1')) {
        PerfilUsuario.fromJson(Map<String, dynamic>.from(
            jsonDecode(dados['perfil_v1']!) as Map));
      }
      if (dados.containsKey('equipamentos_v1')) {
        (jsonDecode(dados['equipamentos_v1']!) as List)
            .map((e) => '$e')
            .toList();
      }
      if (dados.containsKey('sessao_ativa')) {
        Map<String, dynamic>.from(jsonDecode(dados['sessao_ativa']!) as Map);
      }
      if (dados.containsKey('pesagens_v1')) {
        (jsonDecode(dados['pesagens_v1']!) as List)
            .map((e) => Pesagem.fromJson(Map<String, dynamic>.from(e as Map)))
            .toList();
      }
      if (dados.containsKey('medidas_v1')) {
        (jsonDecode(dados['medidas_v1']!) as List)
            .map((e) => Medida.fromJson(Map<String, dynamic>.from(e as Map)))
            .toList();
      }
      if (dados.containsKey('fotos_v1')) {
        (jsonDecode(dados['fotos_v1']!) as List)
            .map((e) =>
                FotoEvolucao.fromJson(Map<String, dynamic>.from(e as Map)))
            .toList();
      }
    } catch (_) {
      throw const FormatException(
          'O arquivo está corrompido ou não é um backup do Treino AI.');
    }
    return BackupArquivo.deDados(
      json: texto,
      dados: dados,
      versaoApp: doc['appVersion'] is String ? doc['appVersion'] as String : null,
      exportadoEm: DateTime.tryParse('${doc['exportedAt'] ?? ''}'),
    );
  }

  /// Aplica um backup já validado. Escreve programas/histórico pelo salvar()
  /// — os dados atuais primeiro giram para o backup automático, então uma
  /// importação ruim pode ser desfeita em "Restaurar backup automático".
  /// Chaves ausentes no arquivo mantêm os dados atuais.
  Future<void> importarArquivo(BackupArquivo bak) async {
    if (bak.dados.containsKey('programas_v3')) {
      programas = (jsonDecode(bak.dados['programas_v3']!) as List)
          .map((e) => Programa.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
    }
    if (bak.dados.containsKey('historico_v2')) {
      historico = (jsonDecode(bak.dados['historico_v2']!) as List)
          .map((e) => Sessao.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
    }
    await salvar();
    final p = await SharedPreferences.getInstance();
    if (bak.dados.containsKey('perfil_v1')) {
      perfil = PerfilUsuario.fromJson(Map<String, dynamic>.from(
          jsonDecode(bak.dados['perfil_v1']!) as Map));
      await p.setString('perfil_v1', bak.dados['perfil_v1']!);
    }
    if (bak.dados.containsKey('equipamentos_v1')) {
      equipamentos = (jsonDecode(bak.dados['equipamentos_v1']!) as List)
          .map((e) => '$e')
          .toList();
      await p.setString('equipamentos_v1', bak.dados['equipamentos_v1']!);
    }
    if (bak.dados.containsKey('sessao_ativa')) {
      sessaoAtiva = Map<String, dynamic>.from(
          jsonDecode(bak.dados['sessao_ativa']!) as Map);
      await p.setString('sessao_ativa', bak.dados['sessao_ativa']!);
    }
    // Evolução: pesagens e medidas são restauradas por inteiro. As fotos
    // voltam só como registro — os arquivos em si não vão no backup; se o
    // app foi reinstalado, a tela de Evolução avisa e pula os arquivos
    // que não existem mais.
    if (bak.dados.containsKey('pesagens_v1')) {
      pesagens = (jsonDecode(bak.dados['pesagens_v1']!) as List)
          .map((e) => Pesagem.fromJson(Map<String, dynamic>.from(e as Map)))
          .where((x) => x.peso > 0 && x.data.isNotEmpty)
          .toList()
        ..sort((a, b) => a.data.compareTo(b.data));
      await p.setString('pesagens_v1', bak.dados['pesagens_v1']!);
    }
    if (bak.dados.containsKey('medidas_v1')) {
      medidas = (jsonDecode(bak.dados['medidas_v1']!) as List)
          .map((e) => Medida.fromJson(Map<String, dynamic>.from(e as Map)))
          .where((x) => x.temAlguma && x.data.isNotEmpty)
          .toList()
        ..sort((a, b) => a.data.compareTo(b.data));
      await p.setString('medidas_v1', bak.dados['medidas_v1']!);
    }
    if (bak.dados.containsKey('fotos_v1')) {
      fotos = (jsonDecode(bak.dados['fotos_v1']!) as List)
          .map((e) =>
              FotoEvolucao.fromJson(Map<String, dynamic>.from(e as Map)))
          .where((x) => x.arquivo.isNotEmpty && x.data.isNotEmpty)
          .toList()
        ..sort((a, b) => a.data.compareTo(b.data));
      await p.setString('fotos_v1', bak.dados['fotos_v1']!);
    }
    notifyListeners();
  }
}

final AppState appState = AppState();

/// Aba selecionada na tela principal: 0 = Treinos, 1 = Gerar com IA.
final ValueNotifier<int> abaAtual = ValueNotifier<int>(0);

// Base de exercícios de domínio público (Free Exercise DB, licença Unlicense).
const String _kUrlDados =
    'https://raw.githubusercontent.com/yuhonas/free-exercise-db/main/dist/exercises.json';
const String _kBaseImg =
    'https://raw.githubusercontent.com/yuhonas/free-exercise-db/main/exercises/';

const Set<String> _palavrasVazias = {'the', 'a', 'an', 'with', 'on', 'of', 'and', 'to'};

Set<String> tokensDe(String s) => normalizar(s)
    .split(' ')
    .where((t) => t.isNotEmpty && !_palavrasVazias.contains(t))
    .toSet();

class ExEntrada {
  final String id;
  final String nome;
  final String norm;
  final List<String> imagens;
  final Set<String> tokens;

  ExEntrada(this.id, this.nome, this.imagens)
      : norm = normalizar(nome),
        tokens = tokensDe(nome);
}

class ExDb {
  ExDb._();
  static final ExDb instance = ExDb._();

  List<ExEntrada> _entradas = [];
  final Map<String, ExEntrada?> _cache = {};
  Future<void>? _carregando;

  bool get pronto => _entradas.isNotEmpty;

  Future<void> garantir() {
    if (pronto) return Future.value();
    return _carregando ??= _carregar().whenComplete(() => _carregando = null);
  }

  void limparCache() => _cache.clear();

  List<ExEntrada> _parse(List dados) => dados.map<ExEntrada>((e) {
        final m = e as Map;
        final imgs = ((m['im'] as List?) ?? []).map((x) => '$x').toList();
        return ExEntrada('${m['i']}', '${m['n']}', imgs);
      }).toList();

  Future<void> _carregar() async {
    final prefs = await SharedPreferences.getInstance();
    final guardado = prefs.getString('exdb_v1');
    if (guardado != null) {
      try {
        _entradas = _parse(jsonDecode(guardado) as List);
        if (_entradas.isNotEmpty) return;
      } catch (_) {}
    }
    try {
      final resp = await http
          .get(Uri.parse(_kUrlDados))
          .timeout(const Duration(seconds: 40));
      if (resp.statusCode != 200) return;
      final lista = jsonDecode(utf8.decode(resp.bodyBytes)) as List;
      final minimo = lista.map((e) {
        final m = e as Map;
        return {'i': m['id'], 'n': m['name'], 'im': m['images'] ?? []};
      }).toList();
      final parsed = _parse(minimo);
      if (parsed.isNotEmpty) {
        _entradas = parsed;
        await prefs.setString('exdb_v1', jsonEncode(minimo));
      }
    } catch (_) {}
  }

  /// Melhor correspondência para um nome em inglês.
  ExEntrada? buscar(String consulta) {
    final q = tokensDe(consulta);
    if (q.isEmpty || _entradas.isEmpty) return null;
    ExEntrada? melhor;
    double melhorScore = 0;
    for (final e in _entradas) {
      final inter = q.intersection(e.tokens).length;
      if (inter == 0) continue;
      final cobertura = inter / q.length;
      if (cobertura < 0.67) continue;
      final extras = e.tokens.length - inter;
      final score = cobertura - 0.03 * extras;
      if (score > melhorScore) {
        melhorScore = score;
        melhor = e;
      }
    }
    return melhor;
  }

  ExEntrada? entradaPara(Exercicio ex) {
    if (!pronto) return null;
    final chave = '${ex.nomeEn ?? ''}|${ex.nome}';
    if (_cache.containsKey(chave)) return _cache[chave];
    String? en = ex.nomeEn;
    if (en == null || en.trim().isEmpty) en = enPorNomePt(ex.nome);
    ExEntrada? r;
    if (en != null) r = buscar(en);
    r ??= buscar(ex.nome);
    _cache[chave] = r;
    return r;
  }

  List<ExEntrada> pesquisar(String texto, {int max = 40}) {
    final q = normalizar(texto);
    if (q.isEmpty) return [];
    final partes = q.split(' ');
    final r = _entradas.where((e) => partes.every((p) => e.norm.contains(p))).toList();
    r.sort((a, b) => a.nome.length.compareTo(b.nome.length));
    return r.length > max ? r.sublist(0, max) : r;
  }
}

/// Foto do exercício; alterna entre os dois quadros para simular a animação.
class ExercicioImagem extends StatefulWidget {
  final Exercicio exercicio;
  final double altura;
  final double? largura;
  final BoxFit ajuste;

  const ExercicioImagem({
    super.key,
    required this.exercicio,
    this.altura = 80,
    this.largura,
    this.ajuste = BoxFit.cover,
  });

  @override
  State<ExercicioImagem> createState() => _ExercicioImagemState();
}

class _ExercicioImagemState extends State<ExercicioImagem> {
  Timer? _timer;
  bool _quadro2 = false;

  @override
  void initState() {
    super.initState();
    ExDb.instance.garantir().then((_) {
      if (mounted) setState(() {});
    });
    _timer = Timer.periodic(const Duration(milliseconds: 1000), (_) {
      if (mounted) setState(() => _quadro2 = !_quadro2);
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Widget _placeholder() => Container(
        color: const Color(0xFF2A221E),
        alignment: Alignment.center,
        child: const Icon(Icons.fitness_center, color: Colors.white24, size: 28),
      );

  @override
  Widget build(BuildContext context) {
    final entrada = ExDb.instance.entradaPara(widget.exercicio);
    Widget conteudo;
    if (entrada == null || entrada.imagens.isEmpty) {
      conteudo = _placeholder();
    } else {
      final u0 = _kBaseImg + entrada.imagens[0];
      final u1 = entrada.imagens.length > 1 ? _kBaseImg + entrada.imagens[1] : null;
      conteudo = ColoredBox(
        color: kFundoCard,
        child: Stack(
          fit: StackFit.expand,
          children: [
            Image.network(
              u0,
              fit: widget.ajuste,
              gaplessPlayback: true,
              errorBuilder: (context, error, stack) => _placeholder(),
              loadingBuilder: (context, child, progresso) => progresso == null
                  ? child
                  : const Center(child: CircularProgressIndicator(strokeWidth: 2)),
            ),
            if (u1 != null)
              AnimatedOpacity(
                opacity: _quadro2 ? 1 : 0,
                duration: const Duration(milliseconds: 250),
                child: Image.network(
                  u1,
                  fit: widget.ajuste,
                  gaplessPlayback: true,
                  errorBuilder: (context, error, stack) => const SizedBox.shrink(),
                ),
              ),
          ],
        ),
      );
    }
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0.0, end: 1.0),
      duration: const Duration(milliseconds: 350),
      curve: Curves.easeOutCubic,
      builder: (context, v, child) => Opacity(
        opacity: v,
        child: Transform.scale(scale: 0.96 + 0.04 * v, child: child),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(12),
        child:
            SizedBox(height: widget.altura, width: widget.largura, child: conteudo),
      ),
    );
  }
}

/// Vídeo de demonstração do exercício em loop (sem áudio). Enquanto o vídeo
/// carrega, ou quando não há vídeo para o exercício / sem internet, mostra
/// a imagem animada de sempre (ExercicioImagem) como capa.
class ExercicioVideo extends StatefulWidget {
  final Exercicio exercicio;
  final double altura;
  final double? largura;
  final BoxFit ajuste;

  const ExercicioVideo({
    super.key,
    required this.exercicio,
    this.altura = 240,
    this.largura,
    this.ajuste = BoxFit.contain,
  });

  @override
  State<ExercicioVideo> createState() => _ExercicioVideoState();
}

class _ExercicioVideoState extends State<ExercicioVideo> {
  VideoPlayerController? _ctrl;
  bool _erro = false;
  int _geracao = 0;

  @override
  void initState() {
    super.initState();
    _iniciar();
  }

  @override
  void didUpdateWidget(ExercicioVideo oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (videoSlugPara(widget.exercicio) !=
        videoSlugPara(oldWidget.exercicio)) {
      _iniciar();
    }
  }

  void _iniciar() {
    _geracao++;
    final geracao = _geracao;
    _ctrl?.dispose();
    _ctrl = null;
    _erro = false;
    final slug = videoSlugPara(widget.exercicio);
    if (slug == null) return;
    final ctrl = VideoPlayerController.networkUrl(
      Uri.parse('$_kBaseVideo$slug.mp4'),
      videoPlayerOptions: VideoPlayerOptions(mixWithOthers: true),
    );
    _ctrl = ctrl;
    ctrl.initialize().then((_) {
      if (!mounted || geracao != _geracao) return;
      ctrl.setLooping(true);
      ctrl.setVolume(0);
      ctrl.play();
      setState(() {});
    }).catchError((_) {
      if (!mounted || geracao != _geracao) return;
      setState(() => _erro = true);
    });
  }

  @override
  void dispose() {
    _geracao++;
    _ctrl?.dispose();
    _ctrl = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ctrl = _ctrl;
    if (videoSlugPara(widget.exercicio) == null ||
        _erro ||
        ctrl == null ||
        !ctrl.value.isInitialized) {
      return ExercicioImagem(
        exercicio: widget.exercicio,
        altura: widget.altura,
        largura: widget.largura,
        ajuste: widget.ajuste,
      );
    }
    return ClipRRect(
      borderRadius: BorderRadius.circular(12),
      child: Container(
        color: kFundoCard,
        height: widget.altura,
        width: widget.largura,
        child: FittedBox(
          fit: widget.ajuste,
          clipBehavior: Clip.hardEdge,
          child: SizedBox(
            width: ctrl.value.size.width,
            height: ctrl.value.size.height,
            child: VideoPlayer(ctrl),
          ),
        ),
      ),
    );
  }
}

Future<void> trocarImagem(BuildContext context, Exercicio ex) async {
  await ExDb.instance.garantir();
  if (!context.mounted) return;
  final controller = TextEditingController();
  await showDialog<void>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, setLocal) {
        final resultados = ExDb.instance.pesquisar(controller.text);
        return AlertDialog(
          backgroundColor: kFundoCard,
          title: const Text('Escolher imagem'),
          content: SizedBox(
            width: double.maxFinite,
            height: 380,
            child: Column(
              children: [
                TextField(
                  controller: controller,
                  autofocus: true,
                  onChanged: (_) => setLocal(() {}),
                  decoration: const InputDecoration(
                      hintText: 'Busque em inglês (ex.: bench press)'),
                ),
                const SizedBox(height: 8),
                Expanded(
                  child: ExDb.instance.pronto
                      ? ListView(
                          children: resultados
                              .map<Widget>((e) => ListTile(
                                    dense: true,
                                    title: Text(e.nome),
                                    onTap: () async {
                                      ex.nomeEn = e.nome;
                                      ExDb.instance.limparCache();
                                      await appState.salvar();
                                      if (context.mounted) Navigator.pop(context);
                                    },
                                  ))
                              .toList(),
                        )
                      : const Center(
                          child: Text(
                            'Biblioteca de imagens indisponível.\nConecte-se à internet e tente de novo.',
                            textAlign: TextAlign.center,
                          ),
                        ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Fechar'),
            ),
          ],
        );
      },
    ),
  );
}

Future<void> mostrarImagemGrande(BuildContext context, Exercicio ex) {
  return showDialog<void>(
    context: context,
    builder: (dialogContext) => Dialog(
      backgroundColor: kFundoCard,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ExercicioVideo(
              exercicio: ex,
              altura: 280,
              largura: double.infinity,
              ajuste: BoxFit.contain,
            ),
            const SizedBox(height: 12),
            Text(
              ex.nome,
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 8),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                TextButton(
                  onPressed: () async {
                    Navigator.pop(dialogContext);
                    await trocarImagem(context, ex);
                  },
                  child: const Text('Trocar imagem'),
                ),
                TextButton(
                  onPressed: () => Navigator.pop(dialogContext),
                  child: const Text('Fechar'),
                ),
              ],
            ),
          ],
        ),
      ),
    ),
  );
}

class IaService {
  static const String _promptPlanilha = '''
Analise o arquivo de treino fornecido (foto ou PDF de uma planilha de academia).
Responda SOMENTE com um JSON (lista), sem texto extra, neste formato:
[{
  "dia": "Treino A",
  "gruposMusculares": ["Peito", "Tríceps"],
  "exercicios": [
    {"nome": "Supino Reto", "nomeEn": "Barbell Bench Press", "series": 4, "repeticoes": "10-12", "descanso": 90, "carga": 0}
  ]
}]
Regras: "descanso" em segundos (use 60 se não constar), "carga" em kg (use 0 se não constar),
"series" é um número inteiro e "repeticoes" é texto. Escreva os nomes em português.
"nomeEn" é o nome padrão do exercício em inglês (usado para buscar a imagem).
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

  // ---------- provedor único: Groq (a chave vem embutida no build) ----------

  static Future<String> _gerarGroq(
      String prompt, Uint8List? bytes, String? mime) async {
    final conteudo = <Map<String, dynamic>>[
      {'type': 'text', 'text': prompt},
    ];
    if (bytes != null && mime != null) {
      if (mime == 'application/pdf') {
        throw IaAviso(
            'A Groq lê só imagens (foto, JPG ou PNG). Para PDF, tire um print da planilha.');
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

    // A Groq (plano gratuito, modelo qwen/qwen3.8-27b) rejeita com HTTP 413
    // qualquer pedido cujo total (prompt + max_completion_tokens) passe de
    // 8.000 tokens por minuto — e esperar não resolve, o mesmo pedido falha
    // sempre. Por isso o teto de conclusão é 4096 e cai ainda mais quando o
    // prompt estimado já está perto do teto (mínimo 2048).
    final tokensPrompt = prompt.length ~/ 4;
    var maxTokens = 4096;
    while (tokensPrompt + maxTokens > 7500 && maxTokens > 2048) {
      maxTokens -= 512;
    }

    final resp = await http
        .post(
          Uri.parse('https://api.groq.com/openai/v1/chat/completions'),
          headers: {
            'Content-Type': 'application/json',
            'Authorization': 'Bearer ${appState.groqKeyEfetiva}',
          },
          body: jsonEncode({
            'model': appState.groqModelo,
            'messages': [
              {'role': 'user', 'content': conteudo},
            ],
            'temperature': 0.2,
            'max_completion_tokens': maxTokens,
          }),
        )
        .timeout(const Duration(seconds: 120));

    final corpo = utf8.decode(resp.bodyBytes);
    if (resp.statusCode != 200) {
      if (resp.statusCode == 413) {
        // 413 da Groq = o pedido passou do teto de tokens por minuto do plano
        // gratuito; não tem nada a ver com imagem. Mostra o motivo real.
        final limite = RegExp(r'Limit (\d+)').firstMatch(corpo)?.group(1);
        final pedido = RegExp(r'Requested (\d+)').firstMatch(corpo)?.group(1);
        final numeros = (limite != null && pedido != null)
            ? ' (limite de $limite tokens por minuto; o pedido tinha $pedido)'
            : '';
        throw IaAviso(
            'A Groq recusou o pedido porque ele ficou grande demais para o plano gratuito (limite de 8.000 tokens por minuto)$numeros. Tente gerar com menos dias por vez.');
      }
      throw Exception('Groq ${resp.statusCode}: $corpo');
    }
    final data = jsonDecode(corpo);
    final msg = data['choices'][0]['message'];
    return (msg['content'] ?? '').toString();
  }

  static Future<String> _gerar(String prompt,
      {Uint8List? bytes, String? mime}) {
    return _comRetentativa(() => _gerarGroq(prompt, bytes, mime));
  }

  static List<Treino> _treinosDeJson(String bruto) {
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

  // ---------- funções do app ----------

  static Future<List<Treino>> lerPlanilha(Uint8List bytes, String mime) async {
    final bruto = await _gerar(_promptPlanilha, bytes: bytes, mime: mime);
    return _treinosDeJson(bruto);
  }

  static String _listaBiblioteca({List<String>? grupos}) {
    final b = StringBuffer();
    kBiblioteca.forEach((grupo, itens) {
      if (grupos != null && !grupos.contains(grupo)) return;
      final partes = <String>[];
      for (final e in itens) {
        partes.add('${e.nome} = ${e.en}');
      }
      final linha = partes.join('; ');
      b.writeln('$grupo: $linha');
    });
    return b.toString();
  }

  static Future<List<Treino>> gerarTreinos({
    required String objetivo,
    required String nivel,
    required int dias,
    required String modalidade,
    required String local,
    required int minutos,
    String observacoes = '',
    PerfilUsuario? perfil,
    List<String>? equipamentos,
  }) async {
    var obsTxt = observacoes.trim();
    // Observações longas incham o prompt e empurram o pedido para o teto de
    // tokens da Groq; 500 caracteres bastam para lesões e preferências.
    if (obsTxt.length > 500) obsTxt = obsTxt.substring(0, 500);
    final obs = obsTxt.isEmpty ? 'nenhuma' : obsTxt;
    // Equipamentos são OPCIONAIS: lista vazia/nula = sem filtro, como antes.
    final equip = equipamentos ?? const <String>[];
    final soPesoCorpo = equip.contains('Nenhum — só peso do corpo');
    final perfilTxt = perfil?.descricaoParaIa() ?? '';
    final tipo = modalidade == 'Calistenia'
        ? 'calistenia'
        : (modalidade == 'Corrida' ? 'corrida' : 'musculacao');
    final semEquip = local.startsWith('Sem equipamentos') || soPesoCorpo;
    String descTipo;
    String regrasTipo;
    List<String>? grupos;

    if (tipo == 'calistenia') {
      descTipo = 'Calistenia (exercícios com o peso do corpo, barra fixa e paralelas)';
      regrasTipo = '''- Use apenas exercícios de calistenia (peso do corpo, barra fixa, paralelas); "carga" é sempre 0.
- Inclua progressões adequadas ao nível (ex.: flexão inclinada, flexão, flexão declinada).
- Em "repeticoes" pode usar repetições ("8-12") ou tempo ("30 s" na prancha).
- Em "gruposMusculares" coloque os grupos trabalhados (ex.: Peito, Costas, Pernas).
- Em geral 5 a 8 exercícios por treino, ajustando séries ao nível e à duração.''';
    } else if (tipo == 'corrida') {
      descTipo = 'Corrida';
      grupos = ['Cardio'];
      regrasTipo = '''- Cada item de "exercicios" é uma etapa da sessão: aquecimento, corrida leve, tiros, caminhada, desaquecimento.
- "series" é quantas vezes a etapa se repete (1 para etapas contínuas) e "repeticoes" é a duração ou a distância (ex.: "30 min", "5 km", "400 m").
- "descanso" é a pausa entre repetições em segundos (0 se for contínuo) e "carga" é sempre 0.
- Use "nomeEn": "Running, Treadmill" para corridas e "Walking, Treadmill" para caminhadas.
- "gruposMusculares" é sempre ["Cardio"]. Varie a intensidade ao longo da semana (leve, intervalado, longo).
- Em geral 3 a 6 etapas por sessão.''';
    } else {
      descTipo = 'Musculação';
      regrasTipo = '''- "carga" é sempre 0 (o aluno ajusta depois).
- Ajuste o número de exercícios (em geral 5 a 8) e as séries à duração e ao nível.''';
    }

    final prompt = '''
Você é um personal trainer experiente. Monte um plano de treino com estas informações:
- Tipo de treino: $descTipo
- Modalidade: $modalidade
- Objetivo: $objetivo
- Nível: $nivel
- Dias de treino por semana: $dias (gere exatamente $dias itens: Treino A, B, C...)
- Local/equipamento: $local
${perfilTxt.isNotEmpty ? '- Perfil do aluno: $perfilTxt\n' : ''}${equip.isNotEmpty && !soPesoCorpo ? '- Equipamentos disponíveis: ${equip.join(', ')}. NÃO use exercícios que exijam equipamentos fora dessa lista.\n' : ''}${semEquip ? '- IMPORTANTE: o aluno NÃO tem nenhum equipamento. Use somente exercícios com o peso do corpo (pode usar cadeira, parede, degrau ou mochila). Não use barras, halteres nem máquinas.\n' : ''}- Duração aproximada de cada treino: $minutos minutos
- Observações do aluno: $obs

Responda SOMENTE com JSON (lista), sem texto extra. Formato de cada item: {"dia": "Treino A - Peito e Tríceps", "gruposMusculares": ["Peito", "Tríceps"], "exercicios": [{"nome": "Supino Reto com Barra", "nomeEn": "Barbell Bench Press", "series": 4, "repeticoes": "8-12", "descanso": 90, "carga": 0}]}.

Regras:
- Nomes dos exercícios em português do Brasil.
- "nomeEn" é o nome do exercício em inglês (usado para buscar a imagem).
- Prefira usar EXATAMENTE os exercícios da biblioteca abaixo (formato "nome = nomeEn") quando fizerem sentido; use outros só se necessário.
- "descanso" em segundos, "series" é número inteiro e "repeticoes" é texto.
$regrasTipo
- Distribua o esforço de forma equilibrada na semana, com descanso entre treinos parecidos.
- Respeite as observações do aluno (lesões, preferências).
- Adapte o volume e a intensidade ao perfil e ao nível do aluno; não prescreva cargas ou volumes além do nível informado.

Biblioteca:
${_listaBiblioteca(grupos: grupos)}
''';
    final bruto = await _gerar(prompt);
    final resultado = _treinosDeJson(bruto);
    if (semEquip) {
      for (final d in resultado) {
        d.modoSem = true;
      }
    }
    return resultado;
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

  static List<Exercicio> _exerciciosDeJson(String bruto) {
    final texto = _extrairJson(bruto);
    if (texto.trim().isEmpty) {
      throw IaAviso('A IA não devolveu resposta. Tente de novo.');
    }
    final decoded = jsonDecode(texto);
    List<dynamic> lista;
    if (decoded is List) {
      lista = decoded;
    } else if (decoded is Map && decoded['exercicios'] is List) {
      lista = decoded['exercicios'] as List;
    } else {
      lista = [decoded];
    }
    return lista
        .map<Exercicio>(
            (e) => Exercicio.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList();
  }

  /// Sugere exercícios para trocar [ex] por um equivalente.
  static Future<List<Exercicio>> sugerirTroca({
    required Treino dia,
    required Exercicio ex,
    required bool semEquip,
    List<String>? equipamentos,
  }) async {
    final equip = equipamentos ?? const <String>[];
    final regra = semEquip
        ? 'Use SOMENTE exercícios sem equipamento (peso do corpo; pode usar cadeira, parede, degrau ou mochila).'
        : equip.isNotEmpty && !equip.contains('Nenhum — só peso do corpo')
            ? 'Use SOMENTE exercícios que possam ser feitos com estes equipamentos: ${equip.join(', ')}. Não sugira exercícios que exijam outros equipamentos.'
            : 'Pode usar equipamentos de academia, halteres e máquinas.';
    final grupos = dia.grupos.isEmpty ? 'não informados' : dia.grupos.join(', ');
    final prompt = '''
Você é um personal trainer experiente. O aluno quer TROCAR o exercício "${ex.nome}" (${ex.series} x ${ex.repeticoes}) do treino "${dia.dia}" (grupos: $grupos).
Sugira 5 exercícios alternativos que trabalhem o MESMO músculo principal.
$regra
Responda SOMENTE com JSON (lista), sem texto extra:
[{"nome": "Flexão de Braço", "nomeEn": "Pushups", "series": 3, "repeticoes": "10-12", "descanso": 60, "carga": 0}]
Nomes em português do Brasil; "nomeEn" é o nome padrão em inglês (usado para buscar a imagem); "carga" sempre 0.
Prefira exercícios da biblioteca abaixo (formato "nome = nomeEn") quando fizerem sentido.

Biblioteca:
${_listaBiblioteca()}
''';
    final r = _exerciciosDeJson(await _gerar(prompt));
    final atual = ex.nome.toLowerCase().trim();
    // Filtro local (opcional): só filtra quando há equipamentos marcados.
    return r
        .where((e) => e.nome.toLowerCase().trim() != atual)
        .where((e) => exercicioCompativel(e.nome, e.nomeEn, equip))
        .toList();
  }

  /// Converte um dia inteiro para a versão sem equipamentos (ou com equipamentos).
  static Future<List<Exercicio>> converterDia({
    required Treino dia,
    required bool semEquip,
  }) async {
    final versao = semEquip
        ? 'SEM EQUIPAMENTOS (somente peso do corpo; pode usar cadeira, parede, degrau ou mochila)'
        : 'COM EQUIPAMENTOS (academia: barras, halteres e máquinas)';
    final atuais = jsonEncode(dia.exercicios.map((e) => e.toJson()).toList());
    final prompt = '''
Você é um personal trainer experiente. Este é o treino "${dia.dia}" (JSON):
$atuais

Crie a versão $versao deste mesmo treino. Troque cada exercício que não se encaixe por um equivalente que trabalhe o mesmo músculo e mantenha os que já servem. Preserve a ordem e a quantidade de exercícios, e ajuste séries e repetições para ficar equivalente.
Responda SOMENTE com JSON (lista), sem texto extra:
[{"nome": "Flexão de Braço", "nomeEn": "Pushups", "series": 3, "repeticoes": "10-12", "descanso": 60, "carga": 0}]
Nomes em português do Brasil; "nomeEn" é o nome padrão em inglês (usado para buscar a imagem); "carga" sempre 0.
Prefira exercícios da biblioteca abaixo (formato "nome = nomeEn") quando fizerem sentido.

Biblioteca:
${_listaBiblioteca()}
''';
    final r = _exerciciosDeJson(await _gerar(prompt));
    if (r.isEmpty) {
      throw IaAviso('A IA não devolveu exercícios. Tente de novo.');
    }
    return r;
  }
}

const Color kFundoCard = Color(0xFF211D1C);

/// Animação de entrada (fade + deslize) para cards, com stagger simples por índice.
Widget entradaAnimada({required int indice, required Widget filho}) {
  final atraso = (indice * 60).clamp(0, 300);
  return TweenAnimationBuilder<double>(
    tween: Tween(begin: 0.0, end: 1.0),
    duration: Duration(milliseconds: 320 + atraso),
    curve: Curves.easeOutCubic,
    builder: (context, v, child) => Opacity(
      opacity: v,
      child: Transform.translate(
        offset: Offset(0, (1 - v) * 14),
        child: child,
      ),
    ),
    child: filho,
  );
}

void aviso(BuildContext context, String texto) {
  if (!context.mounted) return;
  ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(texto)));
}

/// Comemora os recordes batidos numa sessão (diálogo com troféu). Nada se
/// o treino não bateu recorde nenhum.
Future<void> mostrarRecordes(BuildContext context, List<Recorde> prs) async {
  if (prs.isEmpty || !context.mounted) return;
  await showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      backgroundColor: kFundoCard,
      title: const Row(
        children: [
          Icon(Icons.emoji_events, color: kAmbarDescanso),
          SizedBox(width: 8),
          Text('Novo recorde!'),
        ],
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: prs
            .map((r) => Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text(r.cargaAnterior > 0
                      ? '${r.nome}: ${fmtCarga(r.cargaAnterior)} kg → ${fmtCarga(r.cargaNova)} kg'
                      : '${r.nome}: ${fmtCarga(r.cargaNova)} kg (primeiro registro)'),
                ))
            .toList(),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Boa!'),
        ),
      ],
    ),
  );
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
    return 'Chave da IA inválida ou sem permissão — a chave vem embutida no app; se o erro persistir, reinstale a versão oficial.';
  }
  // (Sem atalho genérico para 413/"too large" aqui: um 413 da Groq sem imagem
  // é o teto de tokens por minuto do plano gratuito, e já chega como IaAviso
  // com o motivo real. Imagem grande de verdade já é barrada antes, no
  // pré-cheque de base64 do _gerarGroq, também como IaAviso.)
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

/// Resultado da leitura de uma planilha por OCR: os dias reconhecidos e as
/// linhas que não deram para entender (mostradas na prévia para o aluno
/// incluir à mão).
class ResultadoOcr {
  final List<Treino> dias;
  final List<String> naoReconhecidas;
  const ResultadoOcr(this.dias, this.naoReconhecidas);
}

/// Importação de planilha por OCR no aparelho (ML Kit, sem nuvem, sem
/// tokens, sem chave de API). O modelo de texto em latim vem embutido no
/// app (google_mlkit_text_recognition), então a leitura funciona sem
/// internet depois de instalado. O que ele faz é ler caracteres — não
/// entende layout como a IA — por isso o resultado sempre passa por uma
/// prévia editável antes de salvar. O descanso padrão é 60 s, a mesma
/// convenção do app (padrão de [Exercicio] e do prompt da planilha para a
/// IA); só muda quando a planilha escreve o descanso.
class OcrPlanilha {
  static final _reDiaLetra =
      RegExp(r'^(treino|dia)\s*([a-f])\b', caseSensitive: false);
  static final _reDiaNumero =
      RegExp(r'^(treino|dia)\s*([1-6])\b', caseSensitive: false);
  static final _reDiaSemana = RegExp(
      r'^(segunda|terca|quarta|quinta|sexta|sabado|domingo)(?:-feira)?\b',
      caseSensitive: false);
  // "4x12", "4 x 10-12", "3x30s", "3 x 45 seg", "4x8–12".
  static final _reSeries = RegExp(
      r'(\d{1,2})\s*[x×]\s*(\d+(?:[.,]\d+)?(?:\s*[-–]\s*\d+(?:[.,]\d+)?)?)\s*(s|seg|segs|segundo|segundos|min|mins|minuto|minutos)?',
      caseSensitive: false);
  static final _reDescanso = RegExp(
      r'descanso\D{0,4}(\d{1,3})\s*(?:s|seg|segs|segundo|segundos)?',
      caseSensitive: false);
  static final _reDescansoSolto =
      RegExp(r'(\d{1,3})\s*(?:s|seg|segs)\b', caseSensitive: false);

  /// Lê o texto de uma foto com o ML Kit, no aparelho. Devolve as linhas
  /// na ordem de leitura (de cima para baixo).
  static Future<List<String>> reconhecerLinhas(String caminhoFoto) async {
    final reconhecedor =
        TextRecognizer(script: TextRecognitionScript.latin);
    try {
      final resultado =
          await reconhecedor.processImage(InputImage.fromFilePath(caminhoFoto));
      final linhas = <String>[];
      for (final bloco in resultado.blocks) {
        for (final linha in bloco.lines) {
          linhas.add(linha.text);
        }
      }
      return linhas;
    } finally {
      await reconhecedor.close();
    }
  }

  static bool _ehCabecalhoTabela(String norm) {
    const palavras = {
      'series',
      'serie',
      'repeticoes',
      'repeticao',
      'reps',
      'descanso',
      'exercicio',
      'exercicios',
      'carga',
      'kg',
      'dia',
      'treino',
      'observacao',
      'obs',
    };
    if (palavras.contains(norm)) return true;
    // Linha só com números/símbolos (ex.: "1 2 3" ou "---").
    if (RegExp(r'^[\d\s\|\-\–\/x×\.]+$').hasMatch(norm)) return true;
    return false;
  }

  static String? _diaDoCabecalho(String linha) {
    final t = linha.trim();
    final letra = _reDiaLetra.firstMatch(t);
    if (letra != null) return 'Treino ${letra.group(2)!.toUpperCase()}';
    final numero = _reDiaNumero.firstMatch(t);
    if (numero != null) return 'Treino ${numero.group(2)!}';
    final semana = _reDiaSemana.firstMatch(t);
    if (semana != null) {
      const nomes = {
        'segunda': 'Segunda',
        'terca': 'Terça',
        'quarta': 'Quarta',
        'quinta': 'Quinta',
        'sexta': 'Sexta',
        'sabado': 'Sábado',
        'domingo': 'Domingo',
      };
      return nomes[normalizar(semana.group(1)!)] ?? 'Treino';
    }
    return null;
  }

  static String _limparNome(String s) {
    var t = s.trim();
    // "1. Supino reto" / "1 - Supino reto" / "A) Supino reto".
    t = t.replaceFirst(RegExp(r'^\d{1,2}[.)\-–]\s*'), '');
    t = t.replaceFirst(RegExp(r'^[a-fA-F][.)]\s*'), '');
    t = t.replaceAll(RegExp(r'\([^)]*\)'), ' ');
    t = t.replaceAll(RegExp(r'[•·\-–—:]+$'), '').trim();
    return t;
  }

  /// Acha um exercício da biblioteca pelo nome lido: exato, depois o
  /// candidato contendo o nome da biblioteca (o mais longo ganha), depois
  /// o nome da biblioteca contendo o candidato (o mais curto ganha;
  /// empate = ambíguo, não arrisca).
  static ExBib? _acharNaBiblioteca(String candidato) {
    final alvo = normalizar(candidato.replaceAll(RegExp(r'\([^)]*\)'), ' '));
    if (alvo.length < 3) return null;
    for (final itens in kBiblioteca.values) {
      for (final e in itens) {
        if (normalizar(e.nome) == alvo) return e;
      }
    }
    ExBib? melhor;
    var melhorTam = 0;
    for (final itens in kBiblioteca.values) {
      for (final e in itens) {
        final n = normalizar(e.nome);
        if (n.length > 3 && alvo.contains(n) && n.length > melhorTam) {
          melhor = e;
          melhorTam = n.length;
        }
      }
    }
    if (melhor != null) return melhor;
    melhor = null;
    melhorTam = 1 << 30;
    var empate = false;
    for (final itens in kBiblioteca.values) {
      for (final e in itens) {
        final n = normalizar(e.nome);
        if (alvo.length >= 5 && n.contains(alvo)) {
          if (n.length < melhorTam) {
            melhor = e;
            melhorTam = n.length;
            empate = false;
          } else if (n.length == melhorTam) {
            empate = true;
          }
        }
      }
    }
    if (melhor != null && !empate) return melhor;
    return null;
  }

  /// Transforma as linhas lidas em dias de treino. Regras determinísticas,
  /// sem IA: cabeçalho de dia ("Treino A", "Dia 2", "Segunda") abre um
  /// novo dia; cabeçalho de grupo ("Peito") vale de fallback para os
  /// grupos do dia; linha com "4x12" vira exercício (nome antes, descanso
  /// depois); nome sozinho numa linha vale para a linha seguinte que só
  /// tem as séries; o resto vai para [ResultadoOcr.naoReconhecidas].
  static ResultadoOcr parseTexto(List<String> linhasBrutas) {
    final dias = <Treino>[];
    final naoReconhecidas = <String>[];
    var diaAtual =
        Treino(id: novoId(), dia: 'Treino A', grupos: [], exercicios: []);
    String? grupoCabecalhoDia;
    ExBib? pendente;
    Exercicio? ultimo;
    var ultimoSemDescanso = false;

    void fecharDia() {
      if (diaAtual.exercicios.isEmpty) return;
      final grupos = <String>[];
      for (final ex in diaAtual.exercicios) {
        final g = grupoDe(ex.nome);
        if (g != null && !grupos.contains(g)) grupos.add(g);
      }
      if (grupos.isEmpty && grupoCabecalhoDia != null) {
        grupos.add(grupoCabecalhoDia!);
      }
      diaAtual.grupos = grupos;
      dias.add(diaAtual);
    }

    for (final linhaBruta in linhasBrutas) {
      final linha = linhaBruta.trim();
      if (linha.isEmpty) continue;
      final norm = normalizar(linha);
      if (norm.isEmpty) continue;
      if (_ehCabecalhoTabela(norm)) continue;

      // Linha só de descanso: vale para o último exercício, se ele não
      // tinha descanso escrito.
      if (RegExp(r'^descanso\b', caseSensitive: false).hasMatch(linha)) {
        final m = _reDescanso.firstMatch(linha);
        if (m != null && ultimo != null && ultimoSemDescanso) {
          ultimo.descanso = int.parse(m.group(1)!).clamp(0, 600);
          ultimoSemDescanso = false;
        }
        continue;
      }

      final dia = _diaDoCabecalho(linha);
      if (dia != null) {
        fecharDia();
        diaAtual =
            Treino(id: novoId(), dia: dia, grupos: [], exercicios: []);
        grupoCabecalhoDia = null;
        pendente = null;
        ultimo = null;
        continue;
      }

      String? grupo;
      for (final g in kBiblioteca.keys) {
        if (normalizar(g) == norm) grupo = g;
      }
      if (grupo != null) {
        grupoCabecalhoDia = grupo;
        continue;
      }

      final mSeries = _reSeries.firstMatch(linha);
      if (mSeries != null) {
        final antes = linha.substring(0, mSeries.start).trim();
        ExBib? bib;
        if (antes.isNotEmpty) {
          bib = _acharNaBiblioteca(_limparNome(antes));
        } else if (pendente != null) {
          bib = pendente;
        }
        if (bib == null) {
          naoReconhecidas.add(linha);
          pendente = null;
          continue;
        }
        final depois = linha.substring(mSeries.end).trim();
        final series = int.parse(mSeries.group(1)!).clamp(1, 20);
        final repsNum = mSeries.group(2)!.replaceAll(',', '.');
        final unidade = (mSeries.group(3) ?? '').toLowerCase();
        final String repeticoes;
        if (unidade.startsWith('s')) {
          repeticoes = '$repsNum s';
        } else if (unidade.startsWith('m')) {
          repeticoes = '$repsNum min';
        } else {
          repeticoes = repsNum;
        }
        var descanso = 60;
        var comDescanso = false;
        final mDesc = _reDescanso.firstMatch(depois);
        if (mDesc != null) {
          descanso = int.parse(mDesc.group(1)!).clamp(0, 600);
          comDescanso = true;
        } else {
          final mSolto = _reDescansoSolto.firstMatch(depois);
          if (mSolto != null) {
            descanso = int.parse(mSolto.group(1)!).clamp(0, 600);
            comDescanso = true;
          }
        }
        final ex = Exercicio(
          nome: bib.nome,
          nomeEn: bib.en.isEmpty ? null : bib.en,
          series: series,
          repeticoes: repeticoes,
          descanso: descanso,
          carga: 0,
        );
        diaAtual.exercicios.add(ex);
        ultimo = ex;
        ultimoSemDescanso = !comDescanso;
        pendente = null;
        continue;
      }

      final bib = _acharNaBiblioteca(_limparNome(linha));
      if (bib != null) {
        pendente = bib;
        continue;
      }
      naoReconhecidas.add(linha);
      pendente = null;
    }
    fecharDia();
    return ResultadoOcr(dias, naoReconhecidas);
  }
}

/// Prévia da planilha lida pelo OCR no celular: o aluno revisa, troca,
/// edita ou remove exercícios antes de salvar. Nada é salvo sem ele tocar
/// em "Salvar nos meus treinos". Reaproveita o padrão da prévia do Gerar
/// ([TrocarExercicioScreen] e o diálogo de edição).
class PreviaOcrScreen extends StatefulWidget {
  final ResultadoOcr resultado;
  const PreviaOcrScreen({super.key, required this.resultado});

  @override
  State<PreviaOcrScreen> createState() => _PreviaOcrScreenState();
}

class _PreviaOcrScreenState extends State<PreviaOcrScreen> {
  late List<Treino> _dias;
  late List<String> _naoReconhecidas;
  final TextEditingController _nomePrograma =
      TextEditingController(text: 'Meu treino');

  @override
  void initState() {
    super.initState();
    _dias = widget.resultado.dias;
    _naoReconhecidas = widget.resultado.naoReconhecidas;
  }

  @override
  void dispose() {
    _nomePrograma.dispose();
    super.dispose();
  }

  Future<void> _salvar() async {
    final dias = _dias.where((d) => d.exercicios.isNotEmpty).toList();
    if (dias.isEmpty) {
      aviso(context, 'Não há exercícios para salvar.');
      return;
    }
    final nome = _nomePrograma.text.trim().isEmpty
        ? 'Meu treino'
        : _nomePrograma.text.trim();
    appState.programas.add(
        Programa(id: novoId(), nome: nome, tipo: 'Musculação', dias: dias));
    await appState.salvar();
    if (!mounted) return;
    aviso(context, 'Treino "$nome" salvo com ${dias.length} dia(s)!');
    abaAtual.value = 0;
    Navigator.pop(context);
  }

  Future<void> _trocarNaPrevia(Treino t, Exercicio ex) async {
    final novo = await Navigator.push<Exercicio>(
      context,
      MaterialPageRoute(
          builder: (_) => TrocarExercicioScreen(treino: t, exercicio: ex)),
    );
    if (novo == null || !mounted) return;
    setState(() {
      ex.nome = novo.nome;
      ex.nomeEn = novo.nomeEn;
      ex.series = novo.series;
      ex.repeticoes = novo.repeticoes;
      ex.descanso = novo.descanso;
      ex.carga = 0;
    });
  }

  void _removerNaPrevia(Treino t, Exercicio ex) {
    setState(() => t.exercicios.remove(ex));
  }

  Future<void> _editarNaPrevia(Treino t, Exercicio ex) async {
    final series = TextEditingController(text: '${ex.series}');
    final reps = TextEditingController(text: ex.repeticoes);
    final descanso = TextEditingController(text: '${ex.descanso}');
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: kFundoCard,
        title: Text(ex.nome),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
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
              decoration:
                  const InputDecoration(labelText: 'Descanso (segundos)'),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancelar',
                style: TextStyle(color: Colors.white54)),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Salvar'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() {
      ex.series = paraInt(series.text, ex.series).clamp(1, 20).toInt();
      if (reps.text.trim().isNotEmpty) ex.repeticoes = reps.text.trim();
      ex.descanso = paraInt(descanso.text, ex.descanso).clamp(0, 600).toInt();
    });
  }

  Future<void> _adicionarNaPrevia(Treino t) async {
    final item = await escolherDaBiblioteca(context);
    if (item == null || !mounted) return;
    setState(() {
      t.exercicios.add(Exercicio(
        nome: item.nome,
        nomeEn: item.en.isEmpty ? null : item.en,
        series: 3,
        repeticoes: '10-12',
        descanso: 60,
        carga: 0,
      ));
    });
  }

  Widget _cartaoResultado(Treino t) {
    return Card(
      color: Theme.of(context).colorScheme.surface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(t.dia,
                style:
                    const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
            const SizedBox(height: 8),
            ...t.exercicios.map<Widget>((e) => Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                            '• ${e.nome} — ${e.series} × ${e.repeticoes}',
                            style: const TextStyle(color: Colors.white70)),
                      ),
                      IconButton(
                        icon: const Icon(Icons.swap_horiz,
                            color: kAmbar, size: 20),
                        tooltip: 'Trocar exercício',
                        visualDensity: VisualDensity.compact,
                        onPressed: () => _trocarNaPrevia(t, e),
                      ),
                      IconButton(
                        icon: const Icon(Icons.edit_outlined, size: 20),
                        tooltip: 'Editar séries/reps',
                        visualDensity: VisualDensity.compact,
                        onPressed: () => _editarNaPrevia(t, e),
                      ),
                      IconButton(
                        icon: const Icon(Icons.delete_outline,
                            color: Colors.redAccent, size: 20),
                        tooltip: 'Remover exercício',
                        visualDensity: VisualDensity.compact,
                        onPressed: () => _removerNaPrevia(t, e),
                      ),
                    ],
                  ),
                )),
            const SizedBox(height: 4),
            TextButton.icon(
              onPressed: () => _adicionarNaPrevia(t),
              icon: const Icon(Icons.add, size: 18),
              label: const Text('Adicionar exercício'),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text(
          'Revisar planilha lida',
          style: TextStyle(fontWeight: FontWeight.bold, color: kAmbar),
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const Text(
            'Lido no celular, sem internet. Confira tudo — o OCR pode trocar nomes parecidos ou errar números. Toque em trocar, editar ou remover para corrigir.',
            style: TextStyle(color: Colors.white54),
          ),
          if (_naoReconhecidas.isNotEmpty) ...[
            const SizedBox(height: 12),
            Card(
              color: const Color(0xFF33230A),
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16)),
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('Não reconheci estas linhas:',
                        style: TextStyle(
                            fontWeight: FontWeight.bold,
                            color: kAmbarDescanso)),
                    const SizedBox(height: 6),
                    ..._naoReconhecidas.map((l) => Padding(
                          padding: const EdgeInsets.only(bottom: 2),
                          child: Text('• $l',
                              style:
                                  const TextStyle(color: Colors.white70)),
                        )),
                    const SizedBox(height: 6),
                    const Text(
                      'Use "Adicionar exercício" no dia certo para incluí-las.',
                      style: TextStyle(color: Colors.white54, fontSize: 12),
                    ),
                  ],
                ),
              ),
            ),
          ],
          const SizedBox(height: 12),
          TextField(
            controller: _nomePrograma,
            textCapitalization: TextCapitalization.sentences,
            decoration: const InputDecoration(labelText: 'Nome do treino'),
          ),
          const SizedBox(height: 12),
          ..._dias.map<Widget>(_cartaoResultado),
          const SizedBox(height: 8),
          FilledButton.icon(
            onPressed: _salvar,
            icon: const Icon(Icons.save),
            label: const Text('Salvar nos meus treinos'),
            style:
                FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
          ),
        ],
      ),
    );
  }
}

/// A IA só funciona com a chave da Groq embutida no build. Se ela não
/// estiver lá (build sem o segredo), avisa — não há mais tela de chave
/// desde a v2.5.9 (item 6).
Future<bool> garantirChave(BuildContext context) async {
  if (appState.chaveAtiva.isNotEmpty) return true;
  await showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      backgroundColor: kFundoCard,
      title: const Text('IA indisponível'),
      content: const Text(
          'A chave da Groq não está neste app. Reinstale a versão oficial do Treino AI — a chave já vem embutida nela.'),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Fechar'),
        ),
      ],
    ),
  );
  return false;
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

class InfoPrograma {
  final String nome;
  final String tipo;
  InfoPrograma(this.nome, this.tipo);
}

Future<InfoPrograma?> pedirInfoPrograma(
  BuildContext context, {
  String titulo = 'Novo treino',
  String nome = '',
  String tipo = 'Musculação',
  bool cancelavel = true,
}) {
  final controller = TextEditingController(text: nome);
  var tipoAtual = tipo;
  return showDialog<InfoPrograma>(
    context: context,
    barrierDismissible: cancelavel,
    builder: (context) => StatefulBuilder(
      builder: (context, setLocal) => AlertDialog(
        backgroundColor: kFundoCard,
        title: Text(titulo),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: controller,
              autofocus: true,
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(
                labelText: 'Nome do treino',
                hintText: 'Ex.: Hipertrofia ABCD',
              ),
            ),
            const SizedBox(height: 16),
            const Text('Tipo', style: TextStyle(color: Colors.white54)),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: kTiposPrograma
                  .map<Widget>((x) => ChoiceChip(
                        label: Text(x),
                        selected: x == tipoAtual,
                        onSelected: (_) => setLocal(() => tipoAtual = x),
                      ))
                  .toList(),
            ),
          ],
        ),
        actions: [
          if (cancelavel)
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancelar', style: TextStyle(color: Colors.white54)),
            ),
          TextButton(
            onPressed: () {
              final n = controller.text.trim();
              if (n.isEmpty) return;
              Navigator.pop(context, InfoPrograma(n, tipoAtual));
            },
            child: const Text('Salvar'),
          ),
        ],
      ),
    ),
  );
}

Widget bolinhaSerie(int i, bool feita, VoidCallback onTap, {double tamanho = 42}) {
  return GestureDetector(
    onTap: onTap,
    child: Container(
      width: tamanho,
      height: tamanho,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: feita ? kAmbar : Colors.transparent,
        border: Border.all(
            color: feita ? kAmbar : Colors.white38, width: 2),
      ),
      child: feita
          ? Icon(Icons.check, color: Colors.black, size: tamanho * 0.52)
          : Text('${i + 1}',
              style: const TextStyle(
                  color: Colors.white70, fontWeight: FontWeight.bold)),
    ),
  );
}

class BarraDescanso extends StatelessWidget {
  final String nome;
  final int restante;
  final int total;
  final VoidCallback onMais;
  final VoidCallback onFechar;
  final VoidCallback? onPausar;
  final bool pausado;
  final bool comSafeArea;

  const BarraDescanso({
    super.key,
    required this.nome,
    required this.restante,
    required this.total,
    required this.onMais,
    required this.onFechar,
    this.onPausar,
    this.pausado = false,
    this.comSafeArea = true,
  });

  @override
  Widget build(BuildContext context) {
    final acabou = restante == 0;
    // Minutos:segundos em número gigante, na cor âmbar do descanso.
    final mm = (restante ~/ 60).toString().padLeft(2, '0');
    final ss = (restante % 60).toString().padLeft(2, '0');
    final conteudo = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text('Descanso • $nome', style: const TextStyle(color: Colors.white54)),
        if (pausado)
          const Text('Pausado — o relógio não vai vibrar agora',
              style: TextStyle(color: kAmbarDescanso)),
        Text(
          acabou ? 'Bora!' : (pausado ? '$mm:$ss (pausado)' : '$mm:$ss'),
          style: const TextStyle(
              fontSize: 64,
              fontWeight: FontWeight.w900,
              color: kAmbarDescanso,
              height: 1.1),
        ),
        const SizedBox(height: 10),
        LinearProgressIndicator(
          value: total == 0 ? 0 : restante / total,
          color: kAmbarDescanso,
          backgroundColor: kBordaSutil,
          minHeight: 6,
          borderRadius: BorderRadius.circular(3),
        ),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
          children: [
            TextButton(onPressed: onMais, child: const Text('+15s')),
            if (onPausar != null)
              TextButton(
                onPressed: onPausar,
                child: Text(pausado ? 'Retomar' : 'Pausar',
                    style: const TextStyle(color: kAmbarDescanso)),
              ),
            TextButton(
              onPressed: onFechar,
              child: Text(acabou ? 'Fechar' : 'Pular',
                  style: const TextStyle(color: Colors.white54)),
            ),
          ],
        ),
      ],
    );
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
      decoration: const BoxDecoration(
        color: kFundoCard,
        border: Border(top: BorderSide(color: kAmbar, width: 2)),
      ),
      child: comSafeArea ? SafeArea(top: false, child: conteudo) : conteudo,
    );
  }
}

/// Avisos de fim de descanso. Um alarme nativo do Android dispara a notificação,
/// que também aparece (e vibra) no relógio pareado.
class Notificacoes {
  Notificacoes._();

  static const MethodChannel _canal = MethodChannel('treino/alarme');

  static Future<void> iniciar() async {}

  static Future<bool> pedirPermissao() async {
    try {
      return (await _canal.invokeMethod<bool>('pedirNotificacoes')) ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<void> pedirAlarmeExato() async {
    try {
      await _canal.invokeMethod<bool>('pedirAlarmeExato');
    } catch (_) {}
  }

  static Future<bool> _agendar(int segundos, String titulo, String corpo,
      {bool teste = false, bool alarme = false}) async {
    if (segundos <= 0) return false;
    try {
      return (await _canal.invokeMethod<bool>('agendar', {
            'segundos': segundos,
            'titulo': titulo,
            'corpo': corpo,
            'teste': teste,
            'alarme': alarme,
          })) ??
          false;
    } catch (_) {
      return false;
    }
  }

  /// Aviso de fim de descanso com contexto para o relógio: qual exercício,
  /// em qual série e qual é o próximo. O Kotlin (workflow) mostra isso na
  /// notificação espelhada no Watch, com vibração de alarme (contínua, sem
  /// som) e ação Pausar. O [alarme] pede o modo alarme no Android.
  static Future<bool> agendarFimDescanso(
    int segundos,
    String exercicio, {
    int serieAtual = 0,
    int serieTotal = 0,
    String? proximoExercicio,
  }) {
    if (!appState.avisosAtivos) return Future.value(false);
    final serieTxt =
        serieTotal > 0 ? 'Série $serieAtual de $serieTotal • ' : '';
    final proxTxt = proximoExercicio == null || proximoExercicio.isEmpty
        ? ''
        : ' Próximo: $proximoExercicio.';
    return _agendar(segundos, 'Descanso acabou! • $exercicio',
        'Hora de voltar: $serieTxt$exercicio.$proxTxt',
        alarme: true);
  }

  static Future<void> cancelarDescanso() async {
    try {
      await _canal.invokeMethod<bool>('cancelar');
    } catch (_) {}
  }

  static Future<bool> agendarTeste() => _agendar(
      10, 'Treino AI', 'Teste: se o relógio vibrou, está tudo certo!',
      teste: true);

  /// Mostra o aviso imediatamente (sem alarme nativo, mas com vibração de
  /// alarme quando [alarme] é verdadeiro).
  static Future<bool> notificarAgora(String titulo, String corpo,
      {bool teste = false, bool alarme = false}) async {
    try {
      return (await _canal.invokeMethod<bool>('notificarAgora', {
            'titulo': titulo,
            'corpo': corpo,
            'teste': teste,
            'alarme': alarme,
          })) ??
          false;
    } catch (_) {
      return false;
    }
  }

  /// Reforço: quando o cronômetro chega a zero com o app aberto, avisa na hora.
  static Future<void> avisarFimAgora(
    String exercicio, {
    int serieAtual = 0,
    int serieTotal = 0,
    String? proximoExercicio,
  }) async {
    if (!appState.avisosAtivos) return;
    final serieTxt =
        serieTotal > 0 ? 'Série $serieAtual de $serieTotal • ' : '';
    final proxTxt = proximoExercicio == null || proximoExercicio.isEmpty
        ? ''
        : ' Próximo: $proximoExercicio.';
    // Batimento, quando já foi lido: só dá para incluir aqui (com o app
    // aberto); o alarme agendado dispara no Kotlin, sem acesso ao dado.
    final fcTxt = FrequenciaCardiaca.ultimoBpm == null
        ? ''
        : ' ♥ ${FrequenciaCardiaca.ultimoBpm} bpm';
    await notificarAgora('Descanso acabou! • $exercicio',
        'Hora de voltar: $serieTxt$exercicio.$proxTxt$fcTxt',
        alarme: true);
  }

  static Future<String> diagnostico() async {
    try {
      return (await _canal.invokeMethod<String>('diagnostico')) ??
          'Sem resposta do Android.';
    } catch (e) {
      return 'Não consegui consultar o Android: $e';
    }
  }

  static Future<void> abrirAjustesNotificacao() async {
    try {
      await _canal.invokeMethod<bool>('abrirAjustesNotificacao');
    } catch (_) {}
  }

  static Future<void> abrirBateria() async {
    try {
      await _canal.invokeMethod<bool>('abrirBateria');
    } catch (_) {}
  }
}

class _Regiao {
  final String grupo;
  final Path path;
  _Regiao(this.grupo, this.path);
}

/// Regiões tocáveis do corpo, em um espaço de 100 x 220 escalado para [s].
List<_Regiao> _regioes(bool frente, Size s) {
  final sx = s.width / 100;
  final sy = s.height / 220;

  Path rr(double x, double y, double w, double h, [double r = 6]) => Path()
    ..addRRect(RRect.fromRectAndRadius(
        Rect.fromLTWH(x * sx, y * sy, w * sx, h * sy), Radius.circular(r * sx)));

  Path oval(double cx, double cy, double r) => Path()
    ..addOval(Rect.fromCenter(
        center: Offset(cx * sx, cy * sy), width: 2 * r * sx, height: 2 * r * sy));

  final l = <_Regiao>[];
  if (frente) {
    l.add(_Regiao('Peito', rr(31, 40, 18, 20)));
    l.add(_Regiao('Peito', rr(51, 40, 18, 20)));
    l.add(_Regiao('Abdômen', rr(36, 62, 28, 38)));
    l.add(_Regiao('Bíceps', rr(14, 52, 11, 30)));
    l.add(_Regiao('Bíceps', rr(75, 52, 11, 30)));
    l.add(_Regiao('Quadríceps', rr(30, 104, 18, 50)));
    l.add(_Regiao('Quadríceps', rr(52, 104, 18, 50)));
  } else {
    l.add(_Regiao('Costas', rr(32, 40, 36, 24)));
    l.add(_Regiao('Costas', rr(36, 66, 28, 16)));
    l.add(_Regiao('Tríceps', rr(14, 52, 11, 30)));
    l.add(_Regiao('Tríceps', rr(75, 52, 11, 30)));
    l.add(_Regiao('Glúteos', rr(32, 85, 17, 19)));
    l.add(_Regiao('Glúteos', rr(51, 85, 17, 19)));
    l.add(_Regiao('Posterior de Coxa', rr(30, 107, 18, 47)));
    l.add(_Regiao('Posterior de Coxa', rr(52, 107, 18, 47)));
  }
  l.add(_Regiao('Ombros', oval(27, 46, 9)));
  l.add(_Regiao('Ombros', oval(73, 46, 9)));
  l.add(_Regiao('Antebraço', rr(11, 84, 10, 32)));
  l.add(_Regiao('Antebraço', rr(79, 84, 10, 32)));
  l.add(_Regiao('Panturrilha', rr(31, 158, 15, 48)));
  l.add(_Regiao('Panturrilha', rr(54, 158, 15, 48)));
  return l;
}

class _CorpoPainter extends CustomPainter {
  final List<_Regiao> regioes;
  final Set<String> selecionados;

  /// 0..1, vai e volta: dá o "pulso" (brilho) no músculo selecionado.
  final double pulso;

  /// Grupo tocado por último: ganha contorno branco mais forte (flash do toque).
  final String? tocado;

  _CorpoPainter(this.regioes, this.selecionados, {this.pulso = 0, this.tocado});

  @override
  void paint(Canvas canvas, Size size) {
    final sx = size.width / 100;
    final sy = size.height / 220;
    final base = Paint()..color = const Color(0xFF241E19);

    RRect caixa(double x, double y, double w, double h, double r) =>
        RRect.fromRectAndRadius(
            Rect.fromLTWH(x * sx, y * sy, w * sx, h * sy), Radius.circular(r * sx));

    canvas.drawOval(
        Rect.fromCenter(
            center: Offset(50 * sx, 18 * sy), width: 24 * sx, height: 26 * sy),
        base);
    canvas.drawRRect(caixa(45, 30, 10, 10, 3), base);
    canvas.drawRRect(caixa(26, 38, 48, 70, 10), base);
    canvas.drawRRect(caixa(10, 48, 16, 72, 6), base);
    canvas.drawRRect(caixa(74, 48, 16, 72, 6), base);
    canvas.drawRRect(caixa(28, 100, 22, 110, 8), base);
    canvas.drawRRect(caixa(50, 100, 22, 110, 8), base);

    for (final r in regioes) {
      final ativo = selecionados.contains(r.grupo);
      final corAtiva = Color.lerp(
          kAmbar, Colors.white, ativo ? pulso * 0.35 : 0)!;
      canvas.drawPath(
          r.path,
          Paint()
            ..color = ativo ? corAtiva : const Color(0xFF3D322A));
      canvas.drawPath(
        r.path,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = ativo ? 1.2 + pulso * 2.0 : 1.2
          ..color = ativo ? Colors.white : const Color(0xFF201A15),
      );
      // Brilho do pulso: contorno âmbar forja que "respira" sobre o músculo ativo.
      if (ativo) {
        canvas.drawPath(
          r.path,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.0 + pulso * 3.0
            ..color = kAmbar.withValues(alpha: 0.25 + pulso * 0.45),
        );
      }
      if (tocado == r.grupo) {
        canvas.drawPath(
          r.path,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2.5
            ..color = Colors.white,
        );
      }
    }
  }

  @override
  bool shouldRepaint(covariant _CorpoPainter oldDelegate) => true;
}

/// Corpo (frente e costas) em que se toca na parte desejada.
/// O músculo selecionado "pulsa" (brilho cíclico) e o toque acende o músculo.
class CorpoInterativo extends StatefulWidget {
  final Set<String> selecionados;
  final void Function(String grupo) aoTocar;

  const CorpoInterativo({
    super.key,
    required this.selecionados,
    required this.aoTocar,
  });

  @override
  State<CorpoInterativo> createState() => _CorpoInterativoState();
}

class _CorpoInterativoState extends State<CorpoInterativo>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pulso;
  String? _tocado;

  @override
  void initState() {
    super.initState();
    _pulso = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1400),
    )..repeat(reverse: true);
  }

  @override
  void dispose() {
    _pulso.dispose();
    super.dispose();
  }

  Widget _figura(String titulo, bool frente, double pulso) {
    return Column(
      children: [
        Text(titulo, style: const TextStyle(color: Colors.white54)),
        const SizedBox(height: 4),
        SizedBox(
          width: 130,
          height: 286,
          child: LayoutBuilder(
            builder: (context, c) {
              final tamanho = Size(c.maxWidth, c.maxHeight);
              final regioes = _regioes(frente, tamanho);
              return GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTapUp: (d) {
                  for (final r in regioes.reversed) {
                    if (r.path.contains(d.localPosition)) {
                      setState(() => _tocado = r.grupo);
                      widget.aoTocar(r.grupo);
                      return;
                    }
                  }
                },
                child: CustomPaint(
                  size: tamanho,
                  painter: _CorpoPainter(regioes, widget.selecionados,
                      pulso: pulso, tocado: _tocado),
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _pulso,
      builder: (context, _) => Row(
        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
        children: [
          _figura('Frente', true, _pulso.value),
          _figura('Costas', false, _pulso.value),
        ],
      ),
    );
  }
}

/// Corpo interativo + chips com o nome de cada grupo (os dois fazem a mesma seleção).
class SeletorCorpo extends StatelessWidget {
  final Set<String> selecionados;
  final void Function(String grupo) aoTocar;

  const SeletorCorpo({
    super.key,
    required this.selecionados,
    required this.aoTocar,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        CorpoInterativo(selecionados: selecionados, aoTocar: aoTocar),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          alignment: WrapAlignment.center,
          children: kBiblioteca.keys.map<Widget>((g) {
            final ativo = selecionados.contains(g);
            return FilterChip(
              label: Text(g),
              selected: ativo,
              onSelected: (_) => aoTocar(g),
              selectedColor: kAmbar,
              checkmarkColor: Colors.black,
              labelStyle: TextStyle(color: ativo ? Colors.black : Colors.white),
            );
          }).toList(),
        ),
      ],
    );
  }
}

/// Perfil do aluno + equipamentos (tudo OPCIONAL).
/// Se nada for preenchido/marcado, a geração com IA funciona exatamente como antes.
class PerfilScreen extends StatefulWidget {
  const PerfilScreen({super.key});

  @override
  State<PerfilScreen> createState() => _PerfilScreenState();
}

class _PerfilScreenState extends State<PerfilScreen> {
  late final TextEditingController _altura;
  late final TextEditingController _peso;
  late final TextEditingController _idade;
  late String _sexo;
  late String _objetivo;
  late String _nivel;
  late Set<String> _equipamentos;

  @override
  void initState() {
    super.initState();
    final pf = appState.perfil;
    _altura = TextEditingController(
        text: pf.alturaCm == null ? '' : pf.alturaCm!.toStringAsFixed(0));
    _peso = TextEditingController(
        text: pf.pesoKg == null ? '' : fmtCarga(pf.pesoKg!));
    _idade = TextEditingController(
        text: pf.idade == null ? '' : '${pf.idade}');
    _sexo = pf.sexo;
    _objetivo = pf.objetivo.isEmpty ? 'Hipertrofia' : pf.objetivo;
    _nivel = pf.nivel.isEmpty ? 'Iniciante' : pf.nivel;
    _equipamentos = {...appState.equipamentos};
  }

  @override
  void dispose() {
    _altura.dispose();
    _peso.dispose();
    _idade.dispose();
    super.dispose();
  }

  double? get _imc {
    final a = double.tryParse(_altura.text.replaceAll(',', '.'));
    final pe = double.tryParse(_peso.text.replaceAll(',', '.'));
    if (a == null || pe == null || a <= 0 || pe <= 0) return null;
    final m = a / 100;
    return pe / (m * m);
  }

  String get _imcRotulo {
    final v = _imc;
    if (v == null) return '';
    final cat = v < 18.5
        ? 'abaixo do peso'
        : v < 25
            ? 'peso saudável'
            : v < 30
                ? 'sobrepeso'
                : 'obesidade';
    return 'IMC ${v.toStringAsFixed(1)} ($cat)';
  }

  Widget _chips(String titulo, List<String> opcoes, String atual,
      void Function(String) aoMudar) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(titulo, style: const TextStyle(fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: opcoes
                .map<Widget>((o) => ChoiceChip(
                      label: Text(o),
                      selected: o == atual,
                      onSelected: (_) => setState(() => aoMudar(o)),
                    ))
                .toList(),
          ),
        ],
      ),
    );
  }

  Future<void> _salvar() async {
    final altura = double.tryParse(_altura.text.replaceAll(',', '.'));
    final peso = double.tryParse(_peso.text.replaceAll(',', '.'));
    final idade = int.tryParse(_idade.text.trim());
    final pf = PerfilUsuario(
      alturaCm: (altura != null && altura > 0) ? altura : null,
      pesoKg: (peso != null && peso > 0) ? peso : null,
      sexo: _sexo,
      idade: (idade != null && idade > 0) ? idade : null,
      objetivo: _objetivo,
      nivel: _nivel,
    );
    await appState.salvarPerfil(pf);
    await appState.salvarEquipamentos(_equipamentos.toList());
    if (!mounted) return;
    aviso(context, 'Perfil salvo! A IA vai usar esses dados no próximo treino gerado.');
    Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final imcTxt = _imcRotulo;
    return Scaffold(
      appBar: AppBar(title: const Text('Meu perfil')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const Text(
            'Tudo aqui é opcional. Se não preencher nada, nada muda: o treino com IA continua usando só as opções da tela "Gerar com IA".',
            style: TextStyle(color: Colors.white54),
          ),
          const SizedBox(height: 16),
          TextField(
            controller: _altura,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(labelText: 'Altura (cm)'),
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _peso,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(labelText: 'Peso (kg)'),
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _idade,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(labelText: 'Idade (anos)'),
          ),
          const SizedBox(height: 16),
          if (imcTxt.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 16),
              child: Chip(
                label: Text(imcTxt,
                    style: const TextStyle(
                        color: Colors.black, fontWeight: FontWeight.bold)),
                backgroundColor: kAmbar,
              ),
            ),
          _chips('Sexo', ['Feminino', 'Masculino', 'Outro'], _sexo,
              (v) => _sexo = v),
          _chips(
              'Objetivo',
              ['Hipertrofia', 'Emagrecimento', 'Força', 'Condicionamento'],
              _objetivo,
              (v) => _objetivo = v),
          _chips('Nível', ['Iniciante', 'Intermediário', 'Avançado'], _nivel,
              (v) => _nivel = v),
          const Text('Equipamentos que você tem',
              style: TextStyle(fontWeight: FontWeight.bold)),
          const SizedBox(height: 4),
          const Text(
            'Opcional — se não marcar nada, nada muda. Só filtra/restringe a IA quando você marcar pelo menos um item.',
            style: TextStyle(color: Colors.white54),
          ),
          const SizedBox(height: 8),
          ...kEquipamentos.map<Widget>((e) => CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(e),
                value: _equipamentos.contains(e),
                onChanged: (v) => setState(() {
                  if (v == true) {
                    if (e == 'Nenhum — só peso do corpo') {
                      _equipamentos = {e};
                    } else {
                      _equipamentos.remove('Nenhum — só peso do corpo');
                      _equipamentos.add(e);
                    }
                  } else {
                    _equipamentos.remove(e);
                  }
                }),
              )),
          const SizedBox(height: 16),
          FilledButton.icon(
            onPressed: _salvar,
            icon: const Icon(Icons.save),
            label: const Text('Salvar perfil'),
            style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
          ),
        ],
      ),
    );
  }
}

class ConfigScreen extends StatefulWidget {
  const ConfigScreen({super.key});

  @override
  State<ConfigScreen> createState() => _ConfigScreenState();
}

class _ConfigScreenState extends State<ConfigScreen> {
  late final TextEditingController _modeloGroq;
  String _fcStatus = '';

  @override
  void initState() {
    super.initState();
    _modeloGroq = TextEditingController(text: appState.groqModelo);
    if (FrequenciaCardiaca.ultimoBpm != null) {
      _fcStatus = 'Último batimento: ${FrequenciaCardiaca.rotulo}.';
    }
  }

  @override
  void dispose() {
    _modeloGroq.dispose();
    super.dispose();
  }

  Future<void> _salvar() async {
    await appState.salvarConfig(modeloGroq: _modeloGroq.text.trim());
    if (!mounted) return;
    aviso(context, 'Configurações salvas.');
  }

  /// Conecta o relógio: pede a permissão do Health Connect e lê o
  /// batimento mais recente do Galaxy Watch.
  Future<void> _conectarRelogio() async {
    setState(() => _fcStatus = 'Conectando ao Health Connect...');
    final bpm = await FrequenciaCardiaca.lerUltimo();
    if (!mounted) return;
    setState(() {
      _fcStatus = bpm == null
          ? (FrequenciaCardiaca.ultimoErro ?? 'Não consegui ler o batimento.')
          : 'Relógio conectado! Último batimento: ${FrequenciaCardiaca.rotulo}.';
    });
  }

  Future<void> _copiarBackup() async {
    await Clipboard.setData(ClipboardData(text: appState.exportar()));
    if (mounted) {
      aviso(context,
          'Backup copiado! Cole em um bloco de notas ou mande para você mesmo.');
    }
  }

  Future<void> _verBackupAutomatico() async {
    final info = await appState.infoBackup();
    if (!mounted) return;
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: kFundoCard,
        title: const Text('Backup automático'),
        content: Text(info),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Fechar'),
          ),
        ],
      ),
    );
  }

  Future<void> _restaurarBackupAutomatico() async {
    final tem = await appState.temBackupAutomatico();
    if (!mounted) return;
    if (!tem) {
      aviso(context, 'Nenhum backup automático ainda.');
      return;
    }
    final ok = await confirmar(context, 'Restaurar backup automático',
        'Isso substitui seus treinos e histórico atuais pelo backup automático.');
    if (!ok) return;
    final restaurou = await appState.restaurarBackupAutomatico();
    if (mounted) {
      aviso(context, restaurou
          ? 'Backup automático restaurado!'
          : 'Não consegui restaurar o backup automático.');
      setState(() {});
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

  /// Exporta os dados para um arquivo treino-ai-backup-AAAA-MM-DD.json.
  /// Abre o seletor do sistema para o usuário escolher onde salvar
  /// (Downloads, Drive etc.). Nada é enviado para nenhum servidor.
  Future<void> _exportarBackupArquivo() async {
    late final BackupArquivo bak;
    try {
      bak = await appState.exportarArquivo();
    } catch (_) {
      if (mounted) aviso(context, 'Não consegui gerar o backup.');
      return;
    }
    final agora = DateTime.now();
    final nome =
        'treino-ai-backup-${agora.year}-${agora.month.toString().padLeft(2, '0')}-${agora.day.toString().padLeft(2, '0')}.json';
    String? caminho;
    try {
      caminho = await FilePicker.platform.saveFile(
        fileName: nome,
        bytes: utf8.encode(bak.json),
      );
    } catch (_) {
      if (mounted) aviso(context, 'Não consegui salvar o arquivo de backup.');
      return;
    }
    if (caminho == null || !mounted) return; // usuário cancelou
    aviso(context, 'Backup salvo! ${bak.resumo}.');
  }

  /// Importa um arquivo de backup. Valida tudo antes de escrever qualquer
  /// coisa; só aplica depois da confirmação do usuário. Arquivo inválido ou
  /// cancelamento não muda nenhum dado.
  Future<void> _importarBackupArquivo() async {
    FilePickerResult? r;
    try {
      r = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['json'],
        withData: true,
      );
    } catch (_) {
      if (mounted) aviso(context, 'Não consegui abrir o arquivo.');
      return;
    }
    if (r == null || r.files.isEmpty || !mounted) return; // cancelou
    final f = r.files.single;
    Uint8List? bytes = f.bytes;
    if (bytes == null && f.path != null) {
      try {
        bytes = await File(f.path!).readAsBytes();
      } catch (_) {
        bytes = null;
      }
    }
    if (bytes == null) {
      if (mounted) aviso(context, 'Não consegui ler o arquivo.');
      return;
    }
    late final BackupArquivo bak;
    try {
      bak = appState.validarBackupArquivo(utf8.decode(bytes));
    } on FormatException catch (e) {
      if (mounted) {
        aviso(context, 'Arquivo de backup inválido: ${e.message}');
      }
      return;
    } catch (_) {
      if (mounted) {
        aviso(context,
            'Arquivo de backup inválido. Use um arquivo gerado em "Exportar backup".');
      }
      return;
    }
    if (!mounted) return;
    final ok =
        await confirmar(context, 'Importar backup', bak.textoConfirmacao);
    if (!ok) return;
    try {
      await appState.importarArquivo(bak);
    } catch (_) {
      if (mounted) aviso(context, 'Não consegui importar o backup.');
      return;
    }
    if (mounted) {
      aviso(context, 'Backup importado! ${bak.resumo}.');
      setState(() {});
    }
  }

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
                  color: kAmbar)),
          const SizedBox(height: 12),
          const ListTile(
            contentPadding: EdgeInsets.zero,
            leading: Icon(Icons.lock, color: kAmbar),
            title: Text('Groq — chave já está no app'),
            subtitle: Text(
              'A chave vem embutida no app e não precisa ser digitada. A Groq lê só imagens: foto ou JPG/PNG, não PDF.',
              style: TextStyle(color: Colors.white54),
            ),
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
          const SizedBox(height: 16),
          FilledButton(onPressed: _salvar, child: const Text('Salvar')),
          const SizedBox(height: 32),
          const Text('Relógio (Galaxy Watch)',
              style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.bold,
                  color: kAmbar)),
          const SizedBox(height: 4),
          const Text(
            'Quando o descanso acaba, o relógio vibra como um alarme (só vibração, sem som) até você dispensar. Em Ajustes do Android, deixe a bateria do Treino AI como "Sem restrições" para o aviso não atrasar, e no app do relógio (Galaxy Wearable) deixe as notificações do Treino AI ligadas.',
            style: TextStyle(color: Colors.white54),
          ),
          const SizedBox(height: 12),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Avisar ao fim do descanso'),
            subtitle: const Text('Vibração de alarme no celular e no relógio'),
            value: appState.avisosAtivos,
            onChanged: (v) async {
              await appState.salvarAvisos(v);
              if (mounted) setState(() {});
            },
          ),
          const SizedBox(height: 12),
          const Text(
            'Batimentos do relógio (Galaxy Watch): o app lê o batimento mais recente pelo Health Connect — o Samsung Health sincroniza os dados do relógio lá. Ao vivo na tela do relógio só com um app de relógio próprio, que ainda não existe.',
            style: TextStyle(color: Colors.white54),
          ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            onPressed: _conectarRelogio,
            icon: const Icon(Icons.favorite),
            label: const Text('Conectar relógio (Health Connect)'),
          ),
          if (_fcStatus.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(_fcStatus, style: const TextStyle(color: Colors.white70)),
          ],
          const SizedBox(height: 8),
          OutlinedButton.icon(
            onPressed: () async {
              final ok = await Notificacoes.pedirPermissao();
              if (!mounted) return;
              aviso(
                  context,
                  ok
                      ? 'Notificações permitidas.'
                      : 'Se o Android perguntou, toque em "Permitir". Se nada apareceu, ative as notificações do Treino AI nos ajustes do Android.');
            },
            icon: const Icon(Icons.notifications_active),
            label: const Text('Permitir notificações'),
          ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            onPressed: () => Notificacoes.pedirAlarmeExato(),
            icon: const Icon(Icons.alarm),
            label: const Text('Permitir alarmes exatos (aviso no segundo certo)'),
          ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            onPressed: () async {
              final ok = await Notificacoes.agendarTeste();
              if (!mounted) return;
              aviso(
                  context,
                  ok
                      ? 'Teste agendado: bloqueie o celular e aguarde 10 segundos.'
                      : 'Não consegui agendar o aviso. Confira a permissão de notificações.');
            },
            icon: const Icon(Icons.watch),
            label: const Text('Testar aviso no relógio (10 s)'),
          ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            onPressed: () async {
              final ok = await Notificacoes.notificarAgora(
                  'Treino AI', 'Teste imediato: você está vendo este aviso?',
                  teste: true);
              if (!mounted) return;
              aviso(
                  context,
                  ok
                      ? 'Aviso enviado agora. Apareceu no celular e no relógio?'
                      : 'Não consegui enviar o aviso.');
            },
            icon: const Icon(Icons.notification_important),
            label: const Text('Testar aviso agora (sem alarme)'),
          ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            onPressed: () async {
              final texto = await Notificacoes.diagnostico();
              if (!mounted) return;
              showDialog<void>(
                context: context,
                builder: (context) => AlertDialog(
                  backgroundColor: kFundoCard,
                  title: const Text('Diagnóstico dos avisos'),
                  scrollable: true,
                  content: SelectableText(texto),
                  actions: [
                    TextButton(
                      onPressed: () {
                        Navigator.pop(context);
                        Notificacoes.abrirAjustesNotificacao();
                      },
                      child: const Text('Ajustes de notificação'),
                    ),
                    TextButton(
                      onPressed: () {
                        Navigator.pop(context);
                        Notificacoes.abrirBateria();
                      },
                      child: const Text('Bateria'),
                    ),
                    TextButton(
                      onPressed: () => Navigator.pop(context),
                      child: const Text('Fechar'),
                    ),
                  ],
                ),
              );
            },
            icon: const Icon(Icons.fact_check),
            label: const Text('Diagnóstico dos avisos'),
          ),
          const SizedBox(height: 32),
          const Text('Backup',
              style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.bold,
                  color: kAmbar)),
          const SizedBox(height: 4),
          const Text(
            'Seus dados ficam só neste aparelho. Guarde um backup para não perder ao trocar de celular ou reinstalar o app.',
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
          const SizedBox(height: 8),
          OutlinedButton.icon(
            onPressed: _verBackupAutomatico,
            icon: const Icon(Icons.backup),
            label: const Text('Verificar backup automático'),
          ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            onPressed: _restaurarBackupAutomatico,
            icon: const Icon(Icons.restore),
            label: const Text('Restaurar backup automático'),
          ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            onPressed: _exportarBackupArquivo,
            icon: const Icon(Icons.file_download),
            label: const Text('Exportar backup (arquivo)'),
          ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            onPressed: _importarBackupArquivo,
            icon: const Icon(Icons.file_upload),
            label: const Text('Importar backup (arquivo)'),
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

Future<ExBib?> escolherDaBiblioteca(BuildContext context) {
  return Navigator.push<ExBib>(
    context,
    MaterialPageRoute(builder: (_) => const BibliotecaScreen()),
  );
}

class BibliotecaScreen extends StatefulWidget {
  const BibliotecaScreen({super.key});

  @override
  State<BibliotecaScreen> createState() => _BibliotecaScreenState();
}

class _BibliotecaScreenState extends State<BibliotecaScreen> {
  final TextEditingController _busca = TextEditingController();
  String _filtro = '';
  String? _grupo;

  @override
  void dispose() {
    _busca.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final q = normalizar(_filtro);
    final itens = <Widget>[];

    if (q.isEmpty) {
      final g = _grupo;
      itens.add(Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
        child: SeletorCorpo(
          selecionados: g == null ? <String>{} : {g},
          aoTocar: (x) => setState(() => _grupo = (_grupo == x) ? null : x),
        ),
      ));
      if (g == null) {
        itens.add(const Padding(
          padding: EdgeInsets.all(16),
          child: Text(
            'Toque em uma parte do corpo (ou no nome do grupo) para ver os exercícios. Não achou? Digite o nome na busca e use-o como exercício próprio.',
            style: TextStyle(color: Colors.white54),
            textAlign: TextAlign.center,
          ),
        ));
      } else {
        itens.add(Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
          child: Text('Exercícios de $g',
              style: const TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.bold,
                  color: kAmbar)),
        ));
        for (final e in kBiblioteca[g] ?? const <ExBib>[]) {
          itens.add(ListTile(
            title: Text(e.nome),
            subtitle: Text(e.en,
                style: const TextStyle(color: Colors.white38, fontSize: 12)),
            onTap: () => Navigator.pop(context, e),
          ));
        }
      }
    } else {
      final texto = _filtro.trim();
      itens.add(ListTile(
        leading: const Icon(Icons.edit, color: kAmbar),
        title: Text('Usar "$texto" como nome'),
        onTap: () => Navigator.pop(context, ExBib(texto, '')),
      ));
      kBiblioteca.forEach((grupo, lista) {
        for (final e in lista) {
          if (normalizar(e.nome).contains(q) || normalizar(e.en).contains(q)) {
            itens.add(ListTile(
              title: Text(e.nome),
              subtitle: Text('$grupo • ${e.en}',
                  style: const TextStyle(color: Colors.white38, fontSize: 12)),
              onTap: () => Navigator.pop(context, e),
            ));
          }
        }
      });
    }

    return Scaffold(
      appBar: AppBar(
        title: TextField(
          controller: _busca,
          onChanged: (v) => setState(() => _filtro = v),
          decoration: const InputDecoration(
            hintText: 'Buscar exercício...',
            border: InputBorder.none,
          ),
        ),
      ),
      body: ListView(children: itens),
    );
  }
}

Future<List<String>?> escolherGrupos(
  BuildContext context, {
  List<String> inicial = const [],
  String titulo = 'Grupos musculares',
}) {
  return Navigator.push<List<String>>(
    context,
    MaterialPageRoute(
        builder: (_) => GruposScreen(inicial: inicial, titulo: titulo)),
  );
}

class GruposScreen extends StatefulWidget {
  final List<String> inicial;
  final String titulo;

  const GruposScreen({super.key, required this.inicial, required this.titulo});

  @override
  State<GruposScreen> createState() => _GruposScreenState();
}

class _GruposScreenState extends State<GruposScreen> {
  late final Set<String> _sel;

  @override
  void initState() {
    super.initState();
    _sel = {...widget.inicial};
  }

  void _alternar(String g) {
    setState(() {
      if (_sel.contains(g)) {
        _sel.remove(g);
      } else {
        _sel.add(g);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(widget.titulo)),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const Text(
            'Toque no corpo ou no nome para escolher o que vai treinar. Pode marcar mais de um.',
            style: TextStyle(color: Colors.white54),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 12),
          SeletorCorpo(selecionados: _sel, aoTocar: _alternar),
        ],
      ),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: FilledButton(
            onPressed: () {
              final ordenados =
                  kBiblioteca.keys.where((g) => _sel.contains(g)).toList();
              Navigator.pop(context, ordenados);
            },
            style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
            child: Text(_sel.isEmpty
                ? 'Continuar sem grupos'
                : 'Confirmar (${_sel.length})'),
          ),
        ),
      ),
    );
  }
}

class TreinoScreen extends StatefulWidget {
  final String treinoId;
  const TreinoScreen({super.key, required this.treinoId});

  @override
  State<TreinoScreen> createState() => _TreinoScreenState();
}

class _TreinoScreenState extends State<TreinoScreen>
    with WidgetsBindingObserver {
  final Map<Exercicio, int> _feitas = {};
  Timer? _timer;
  int _total = 0;
  int _restante = 0;
  // Horário em que o descanso acaba. O visor é calculado a partir dele —
  // se a tela bloqueia e o app pausa, ao voltar o restante é recalculado
  // e nunca mostra tempo que já passou (item 2).
  DateTime? _fimDescanso;
  String _nomeDescanso = '';
  bool _carregando = false;
  bool _descansoPausado = false;
  int _serieAtualDescanso = 0;
  int _serieTotalDescanso = 0;
  String? _proximoDescanso;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Tela bloqueada e volta: o timer em tela pausa junto com o app, mas o
    // horário de fim não mente — recalcula na hora.
    if (state == AppLifecycleState.resumed) _sincronizarDescanso();
  }

  Treino? get _treino {
    for (final t in appState.todosTreinos) {
      if (t.id == widget.treinoId) return t;
    }
    return null;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    Notificacoes.cancelarDescanso();
    super.dispose();
  }

  // ---------- Descanso ----------
  //
  // O fim do descanso é um HORÁRIO (DateTime), não uma contagem que desce:
  // se a tela bloqueia e o app pausa, ao voltar o visor recalcula o
  // restante a partir do horário — nunca mostra tempo que já passou.

  /// Recalcula o restante a partir do horário de fim. Retorna true quando
  /// o descanso acabou (e dispara o aviso).
  bool _sincronizarDescanso() {
    final fim = _fimDescanso;
    if (fim == null || _descansoPausado) return false;
    final restante = fim.difference(DateTime.now()).inSeconds;
    if (restante <= 0) {
      _timer?.cancel();
      _fimDescanso = null;
      HapticFeedback.heavyImpact();
      Notificacoes.avisarFimAgora(_nomeDescanso,
          serieAtual: _serieAtualDescanso,
          serieTotal: _serieTotalDescanso,
          proximoExercicio: _proximoDescanso);
      if (mounted) setState(() => _restante = 0);
      return true;
    }
    if (mounted) setState(() => _restante = restante);
    return false;
  }

  void _iniciarDescanso(int segundos, String nome,
      {int serieAtual = 0, int serieTotal = 0, String? proximo}) {
    _timer?.cancel();
    if (segundos <= 0) {
      setState(() {
        _total = 0;
        _restante = 0;
        _fimDescanso = null;
      });
      return;
    }
    _fimDescanso = DateTime.now().add(Duration(seconds: segundos));
    setState(() {
      _total = segundos;
      _restante = segundos;
      _nomeDescanso = nome;
      _descansoPausado = false;
      _serieAtualDescanso = serieAtual;
      _serieTotalDescanso = serieTotal;
      _proximoDescanso = proximo;
    });
    Notificacoes.agendarFimDescanso(segundos, nome,
        serieAtual: serieAtual, serieTotal: serieTotal, proximoExercicio: proximo);
    _timer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) {
        t.cancel();
        return;
      }
      if (_sincronizarDescanso()) t.cancel();
    });
  }

  /// Pausa o descanso: para o timer em tela e cancela o alarme nativo, de
  /// forma que o relógio não vibra. Retomar recria o descanso restante.
  void _alternarPausaDescanso() {
    if (_total <= 0) return;
    if (_descansoPausado) {
      _iniciarDescanso(_restante, _nomeDescanso,
          serieAtual: _serieAtualDescanso,
          serieTotal: _serieTotalDescanso,
          proximo: _proximoDescanso);
    } else {
      _sincronizarDescanso();
      _timer?.cancel();
      _fimDescanso = null;
      Notificacoes.cancelarDescanso();
      setState(() => _descansoPausado = true);
    }
  }

  void _fecharDescanso() {
    _timer?.cancel();
    _fimDescanso = null;
    Notificacoes.cancelarDescanso();
    if (!mounted) return;
    setState(() {
      _total = 0;
      _restante = 0;
      _descansoPausado = false;
    });
  }

  // ---------- Séries ----------

  void _marcarSerie(Exercicio ex, int i) {
    final atual = _feitas[ex] ?? 0;
    if (i < atual) {
      setState(() => _feitas[ex] = i);
    } else {
      setState(() => _feitas[ex] = i + 1);
      final t = _treino;
      final idx = t == null ? -1 : t.exercicios.indexOf(ex);
      _iniciarDescanso(ex.descanso, ex.nome,
          serieAtual: i + 1,
          serieTotal: ex.series,
          proximo: (t != null && idx >= 0 && idx + 1 < t.exercicios.length)
              ? t.exercicios[idx + 1].nome
              : null);
    }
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

  Future<void> _novoExercicio(Treino t) async {
    final item = await escolherDaBiblioteca(context);
    if (item == null || !mounted) return;
    await _editarExercicio(t, nomeInicial: item.nome, enInicial: item.en);
  }

  Future<void> _editarExercicio(
    Treino t, {
    Exercicio? ex,
    String? nomeInicial,
    String? enInicial,
  }) async {
    final nome = TextEditingController(text: ex?.nome ?? nomeInicial ?? '');
    String? nomeEn = ex?.nomeEn ?? ((enInicial ?? '').isEmpty ? null : enInicial);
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
              onChanged: (_) => nomeEn = null,
              decoration: InputDecoration(
                labelText: 'Nome',
                suffixIcon: IconButton(
                  icon: const Icon(Icons.menu_book, color: kAmbar),
                  tooltip: 'Biblioteca de exercícios',
                  onPressed: () async {
                    final r = await escolherDaBiblioteca(context);
                    if (r != null) {
                      nome.text = r.nome;
                      nomeEn = r.en.isEmpty ? null : r.en;
                    }
                  },
                ),
              ),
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
        nomeEn: nomeEn,
      ));
    } else {
      ex.nome = nome.text.trim();
      ex.series = s;
      ex.repeticoes = r;
      ex.descanso = d;
      ex.carga = c;
      ex.nomeEn = nomeEn;
    }
    ExDb.instance.limparCache();
    await appState.salvar();
  }

  Future<void> _limparSessaoDoDia(Treino t) async {
    final s = appState.sessaoAtiva;
    if (s != null && s['treinoId'] == t.id) {
      await appState.limparSessaoAtiva();
    }
  }

  Future<void> _trocarExercicio(Treino t, Exercicio ex) async {
    final novo = await Navigator.push<Exercicio>(
      context,
      MaterialPageRoute(
          builder: (_) => TrocarExercicioScreen(treino: t, exercicio: ex)),
    );
    if (novo == null || !mounted) return;
    ex.nome = novo.nome;
    ex.nomeEn = novo.nomeEn;
    ex.series = novo.series;
    ex.repeticoes = novo.repeticoes;
    ex.descanso = novo.descanso;
    ex.carga = 0;
    _feitas.remove(ex);
    ExDb.instance.limparCache();
    await _limparSessaoDoDia(t);
    await appState.salvar();
    if (mounted) aviso(context, 'Exercício trocado por "${novo.nome}".');
  }

  Future<void> _alternarVersao(Treino t) async {
    if (t.exerciciosAlt.isEmpty) return;
    final atual = t.exercicios;
    t.exercicios = t.exerciciosAlt;
    t.exerciciosAlt = atual;
    t.modoSem = !t.modoSem;
    _feitas.clear();
    _fecharDescanso();
    ExDb.instance.limparCache();
    await _limparSessaoDoDia(t);
    await appState.salvar();
  }

  Future<void> _criarVersao(Treino t) async {
    if (t.exercicios.isEmpty) {
      aviso(context, 'Adicione exercícios primeiro.');
      return;
    }
    final querSem = !t.modoSem;
    if (!await garantirChave(context)) return;
    if (!mounted) return;

    setState(() => _carregando = true);
    List<Exercicio> novos = [];
    try {
      novos = await IaService.converterDia(dia: t, semEquip: querSem);
    } catch (e) {
      if (mounted) aviso(context, mensagemErro(e));
    } finally {
      if (mounted) setState(() => _carregando = false);
    }
    if (novos.isEmpty || !mounted) return;

    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: kFundoCard,
        title: Text(querSem ? 'Versão sem equipamentos' : 'Versão com equipamentos'),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'O treino atual fica guardado e você alterna entre as duas versões quando quiser.',
              style: TextStyle(color: Colors.white54),
            ),
            const SizedBox(height: 12),
            ...novos.map<Widget>((e) => Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  child: Text('• ${e.nome} — ${e.series} × ${e.repeticoes}'),
                )),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancelar', style: TextStyle(color: Colors.white54)),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Usar esta versão'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    t.exerciciosAlt = t.exercicios;
    t.exercicios = novos;
    t.modoSem = querSem;
    _feitas.clear();
    _fecharDescanso();
    ExDb.instance.limparCache();
    await _limparSessaoDoDia(t);
    await appState.salvar();
    if (mounted) {
      aviso(context,
          querSem ? 'Treino sem equipamentos ativado.' : 'Treino com equipamentos ativado.');
    }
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
    // Recordes: comparar ANTES de adicionar a sessão ao histórico.
    final prs = appState.detectarRecordes(itens);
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
    if (mounted) {
      if (prs.isNotEmpty) {
        await mostrarRecordes(context, prs);
      } else {
        aviso(context, 'Treino registrado no histórico!');
      }
    }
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
                        style: const TextStyle(color: kAmbar)),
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
    final tipo = appState.programaDe(t)?.tipo ?? 'Musculação';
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
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                GestureDetector(
                  onTap: () => mostrarImagemGrande(context, ex),
                  child: ExercicioImagem(exercicio: ex, altura: 72, largura: 72),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(ex.nome,
                          style: const TextStyle(
                              fontSize: 17, fontWeight: FontWeight.bold)),
                      const SizedBox(height: 2),
                      Text(
                        '${ex.series} × ${ex.repeticoes} • descanso ${ex.descanso}s',
                        style: const TextStyle(color: Colors.white54),
                      ),
                      const SizedBox(height: 6),
                      if (tipo != 'Corrida')
                  ActionChip(
                    avatar: const Icon(Icons.fitness_center, size: 16),
                    label: Text(rotuloCarga(ex.carga, tipo)),
                    onPressed: () => _editarCarga(ex),
                  ),
                      if (tipo != 'Corrida' && ultima != null && ultima != ex.carga)
                        Text(
                          'última vez: ${fmtCarga(ultima)} kg',
                          style: const TextStyle(color: Colors.white38, fontSize: 12),
                        ),
                    ],
                  ),
                ),
                PopupMenuButton<String>(
                  onSelected: (v) {
                    if (v == 'editar') {
                      _editarExercicio(t, ex: ex);
                    } else if (v == 'trocar') {
                      _trocarExercicio(t, ex);
                    } else {
                      _removerExercicio(t, ex);
                    }
                  },
                  itemBuilder: (_) => const [
                    PopupMenuItem(value: 'trocar', child: Text('Trocar exercício')),
                    PopupMenuItem(value: 'editar', child: Text('Editar')),
                    PopupMenuItem(value: 'remover', child: Text('Remover')),
                  ],
                ),
              ],
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: List.generate(
                ex.series,
                (i) => bolinhaSerie(i, i < feitas, () => _marcarSerie(ex, i)),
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
                icon: const Icon(Icons.auto_awesome, color: kAmbar),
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
              if (t.exercicios.isNotEmpty) ...[
                FilledButton.icon(
                  onPressed: () => Navigator.push(
                    context,
                    MaterialPageRoute(
                        builder: (_) => ModoTreinoScreen(treinoId: t.id)),
                  ),
                  icon: const Icon(Icons.play_arrow),
                  label: const Text('Iniciar treino'),
                  style: FilledButton.styleFrom(
                      minimumSize: const Size.fromHeight(52)),
                ),
                const SizedBox(height: 16),
              ],
              if (t.exercicios.isNotEmpty) ...[
                if (t.exerciciosAlt.isNotEmpty)
                  SegmentedButton<bool>(
                    segments: const [
                      ButtonSegment<bool>(
                          value: false,
                          label: Text('Com equipamentos'),
                          icon: Icon(Icons.fitness_center)),
                      ButtonSegment<bool>(
                          value: true,
                          label: Text('Sem equipamentos'),
                          icon: Icon(Icons.accessibility_new)),
                    ],
                    selected: {t.modoSem},
                    onSelectionChanged: (s) {
                      if (s.first != t.modoSem) _alternarVersao(t);
                    },
                  )
                else
                  OutlinedButton.icon(
                    onPressed: _carregando ? null : () => _criarVersao(t),
                    icon: const Icon(Icons.auto_awesome),
                    label: Text(t.modoSem
                        ? 'Criar versão com equipamentos (IA)'
                        : 'Criar versão sem equipamentos (IA)'),
                  ),
                const SizedBox(height: 16),
              ],
              if (t.exercicios.isEmpty)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 40),
                  child: Text(
                    'Nenhum exercício ainda.\nToque no + para adicionar da biblioteca.',
                    textAlign: TextAlign.center,
                  ),
                ),
              ...t.exercicios.asMap().entries.map<Widget>((e) =>
                  entradaAnimada(indice: e.key, filho: _cartaoExercicio(t, e.value))),
              if (t.exercicios.isNotEmpty) ...[
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  onPressed: () => _finalizar(t),
                  icon: const Icon(Icons.flag),
                  label: const Text('Registrar séries marcadas'),
                ),
              ],
            ],
          ),
          floatingActionButton: FloatingActionButton(
            backgroundColor: kAmbar,
            onPressed: () => _novoExercicio(t),
            child: const Icon(Icons.add, color: Colors.black),
          ),
          bottomNavigationBar: _total > 0
              ? BarraDescanso(
                  nome: _nomeDescanso,
                  restante: _restante,
                  total: _total,
                  onMais: () => _iniciarDescanso(_restante + 15, _nomeDescanso,
                      serieAtual: _serieAtualDescanso,
                      serieTotal: _serieTotalDescanso,
                      proximo: _proximoDescanso),
                  onFechar: _fecharDescanso,
                  onPausar: _alternarPausaDescanso,
                  pausado: _descansoPausado,
                )
              : null,
        );
      },
    );
  }
}

class ModoTreinoScreen extends StatefulWidget {
  final String treinoId;
  const ModoTreinoScreen({super.key, required this.treinoId});

  @override
  State<ModoTreinoScreen> createState() => _ModoTreinoScreenState();
}

class _ModoTreinoScreenState extends State<ModoTreinoScreen>
    with WidgetsBindingObserver {
  int _i = 0;
  final Map<Exercicio, int> _feitas = {};
  Timer? _timer;
  int _total = 0;
  int _restante = 0;
  // Horário em que o descanso acaba (mesma correção do item 2 aplicada na
  // tela de treino: o visor recalcula a partir do horário ao voltar).
  DateTime? _fimDescanso;
  String _nomeDescanso = '';
  bool _descansoPausado = false;
  int _serieAtualDescanso = 0;
  int _serieTotalDescanso = 0;
  String? _proximoDescanso;

  // ---------- Timer de execução (exercícios de tempo, ex.: prancha) ----------
  Timer? _timerTempo;
  Exercicio? _tempoEx;
  int _tempoTotal = 0;
  int _tempoRestante = 0;
  bool _tempoRodando = false;
  // Horário em que a série de tempo acaba (mesma lógica do descanso).
  DateTime? _fimTempo;

  // ---------- GPS da corrida (item 3) e batimentos (item 4) ----------
  late final CorridaTracker _corrida = CorridaTracker(aoAtualizar: () {
    if (mounted) setState(() {});
  });
  Timer? _timerFc;
  bool _fcCarregando = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _restaurar();
    final t = _treino;
    if (t != null && t.exercicios.isNotEmpty) {
      _armarTempo(t.exercicios[_i.clamp(0, t.exercicios.length - 1)]);
    }
    // Batimentos: lê o mais recente do relógio e atualiza a cada 30 s
    // durante o treino (item 4). Falha silenciosa quando o Health Connect
    // não está disponível — o treino não depende disso.
    _atualizarFc();
    _timerFc = Timer.periodic(
        const Duration(seconds: 30), (_) => _atualizarFc());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Tela bloqueada e volta: recalcula descanso e tempo de execução a
    // partir dos horários de fim (item 2) e atualiza o batimento.
    if (state == AppLifecycleState.resumed) {
      _sincronizarDescanso();
      _sincronizarTempo();
      _atualizarFc();
    }
  }

  Future<void> _atualizarFc() async {
    if (_fcCarregando || !mounted) return;
    _fcCarregando = true;
    await FrequenciaCardiaca.lerUltimo();
    _fcCarregando = false;
    if (mounted) setState(() {});
  }

  /// Retoma de onde parou se o app foi fechado no meio do treino.
  void _restaurar() {
    final sa = appState.sessaoAtiva;
    final t = _treino;
    if (sa == null || t == null || t.exercicios.isEmpty) return;
    if (sa['treinoId'] != widget.treinoId) return;
    final quando = DateTime.tryParse('${sa['quando']}');
    if (quando == null || DateTime.now().difference(quando).inHours >= 8) return;
    var retomou = false;
    final feitas = sa['feitas'];
    if (feitas is Map) {
      feitas.forEach((k, v) {
        final idx = int.tryParse('$k');
        if (idx != null && idx >= 0 && idx < t.exercicios.length) {
          final n = paraInt(v, 0);
          if (n > 0) {
            _feitas[t.exercicios[idx]] = n;
            retomou = true;
          }
        }
      });
    }
    _i = paraInt(sa['i'], 0).clamp(0, t.exercicios.length - 1).toInt();
    if (retomou) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) aviso(context, 'Retomando de onde você parou.');
      });
    }
  }

  void _persistir() {
    final t = _treino;
    if (t == null) return;
    final m = <int, int>{};
    for (var k = 0; k < t.exercicios.length; k++) {
      final f = _feitas[t.exercicios[k]] ?? 0;
      if (f > 0) m[k] = f;
    }
    appState.salvarSessaoAtiva(t.id, _i, m);
  }

  Treino? get _treino {
    for (final t in appState.todosTreinos) {
      if (t.id == widget.treinoId) return t;
    }
    return null;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timerFc?.cancel();
    _corrida.descartar();
    _timerTempo?.cancel();
    _timer?.cancel();
    Notificacoes.cancelarDescanso();
    super.dispose();
  }

  // ---------- Descanso ----------
  //
  // O fim do descanso é um HORÁRIO (DateTime), não uma contagem que desce:
  // se a tela bloqueia e o app pausa, ao voltar o visor recalcula o
  // restante a partir do horário — nunca mostra tempo que já passou.

  /// Recalcula o restante a partir do horário de fim. Retorna true quando
  /// o descanso acabou (e dispara o aviso).
  bool _sincronizarDescanso() {
    final fim = _fimDescanso;
    if (fim == null || _descansoPausado) return false;
    final restante = fim.difference(DateTime.now()).inSeconds;
    if (restante <= 0) {
      _timer?.cancel();
      _fimDescanso = null;
      HapticFeedback.heavyImpact();
      Notificacoes.avisarFimAgora(_nomeDescanso,
          serieAtual: _serieAtualDescanso,
          serieTotal: _serieTotalDescanso,
          proximoExercicio: _proximoDescanso);
      if (mounted) setState(() => _restante = 0);
      return true;
    }
    if (mounted) setState(() => _restante = restante);
    return false;
  }

  void _iniciarDescanso(int segundos, String nome,
      {int serieAtual = 0, int serieTotal = 0, String? proximo}) {
    _timer?.cancel();
    if (segundos <= 0) {
      setState(() {
        _total = 0;
        _restante = 0;
        _fimDescanso = null;
      });
      return;
    }
    _fimDescanso = DateTime.now().add(Duration(seconds: segundos));
    setState(() {
      _total = segundos;
      _restante = segundos;
      _nomeDescanso = nome;
      _descansoPausado = false;
      _serieAtualDescanso = serieAtual;
      _serieTotalDescanso = serieTotal;
      _proximoDescanso = proximo;
    });
    Notificacoes.agendarFimDescanso(segundos, nome,
        serieAtual: serieAtual, serieTotal: serieTotal, proximoExercicio: proximo);
    _timer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) {
        t.cancel();
        return;
      }
      if (_sincronizarDescanso()) t.cancel();
    });
  }

  /// Pausa o descanso: para o timer em tela e cancela o alarme nativo, de
  /// forma que o relógio não vibra. Retomar recria o descanso restante.
  void _alternarPausaDescanso() {
    if (_total <= 0) return;
    if (_descansoPausado) {
      _iniciarDescanso(_restante, _nomeDescanso,
          serieAtual: _serieAtualDescanso,
          serieTotal: _serieTotalDescanso,
          proximo: _proximoDescanso);
    } else {
      _sincronizarDescanso();
      _timer?.cancel();
      _fimDescanso = null;
      Notificacoes.cancelarDescanso();
      setState(() => _descansoPausado = true);
    }
  }

  void _fecharDescanso() {
    _timer?.cancel();
    _fimDescanso = null;
    Notificacoes.cancelarDescanso();
    if (!mounted) return;
    setState(() {
      _total = 0;
      _restante = 0;
      _descansoPausado = false;
    });
  }

  // ---------- Navegação e séries ----------

  void _ir(int novo) {
    _fecharDescanso();
    setState(() => _i = novo);
    final t = _treino;
    if (t != null && novo >= 0 && novo < t.exercicios.length) {
      _armarTempo(t.exercicios[novo]);
    }
    _persistir();
  }

  void _marcarSerie(Exercicio ex, int i) {
    final atual = _feitas[ex] ?? 0;
    if (i < atual) {
      setState(() => _feitas[ex] = i);
    } else {
      setState(() => _feitas[ex] = i + 1);
      final t = _treino;
      _iniciarDescanso(ex.descanso, ex.nome,
          serieAtual: i + 1,
          serieTotal: ex.series,
          proximo: (t != null && _i + 1 < t.exercicios.length)
              ? t.exercicios[_i + 1].nome
              : null);
    }
    _armarTempo(ex);
    _persistir();
  }

  Future<void> _trocar(Treino t, Exercicio ex) async {
    final novo = await Navigator.push<Exercicio>(
      context,
      MaterialPageRoute(
          builder: (_) => TrocarExercicioScreen(treino: t, exercicio: ex)),
    );
    if (novo == null || !mounted) return;
    _fecharDescanso();
    setState(() {
      ex.nome = novo.nome;
      ex.nomeEn = novo.nomeEn;
      ex.series = novo.series;
      ex.repeticoes = novo.repeticoes;
      ex.descanso = novo.descanso;
      ex.carga = 0;
      _feitas.remove(ex);
    });
    ExDb.instance.limparCache();
    await appState.salvar();
    _armarTempo(ex);
    _persistir();
    if (mounted) aviso(context, 'Exercício trocado por "${novo.nome}".');
  }

  /// Conclui a série atual e inicia o descanso (sem descanso após a última série do treino).
  void _proximaSerie(Exercicio ex, bool ultimoExercicio) {
    final atual = _feitas[ex] ?? 0;
    if (atual >= ex.series) return;
    setState(() => _feitas[ex] = atual + 1);
    final fimDoTreino = ultimoExercicio && atual + 1 >= ex.series;
    if (fimDoTreino) {
      _fecharDescanso();
    } else {
      final t = _treino;
      _iniciarDescanso(ex.descanso, ex.nome,
          serieAtual: atual + 1,
          serieTotal: ex.series,
          proximo: (t != null && _i + 1 < t.exercicios.length)
              ? t.exercicios[_i + 1].nome
              : null);
    }
    _armarTempo(ex);
    _persistir();
  }

  /// Desfaz a última série; se não há séries feitas, volta ao exercício anterior.
  void _serieAnterior(Exercicio ex) {
    final atual = _feitas[ex] ?? 0;
    if (atual > 0) {
      _fecharDescanso();
      setState(() => _feitas[ex] = atual - 1);
    } else if (_i > 0) {
      _ir(_i - 1);
    }
    final t = _treino;
    if (t != null && _i >= 0 && _i < t.exercicios.length) {
      _armarTempo(t.exercicios[_i]);
    }
    _persistir();
  }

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
    setState(() => ex.carga = v);
    await appState.salvar();
  }

  // ---------- Timer de execução (exercícios de tempo) ----------

  /// Prepara o timer de execução para [ex] (duração gravada ou 60 s).
  /// Não inicia a contagem — o aluno toca em "Iniciar".
  void _armarTempo(Exercicio ex) {
    _timerTempo?.cancel();
    _fimTempo = null;
    _tempoEx = ex;
    _tempoTotal = duracaoTempo(ex);
    _tempoRestante = _tempoTotal;
    _tempoRodando = false;
  }

  /// Recalcula o tempo de execução a partir do horário de fim (item 2).
  /// Retorna true quando zerou (e completa a série como tocar em
  /// "Próxima série").
  bool _sincronizarTempo() {
    final fim = _fimTempo;
    if (fim == null || !_tempoRodando) return false;
    final restante = fim.difference(DateTime.now()).inSeconds;
    if (restante <= 0) {
      _timerTempo?.cancel();
      _fimTempo = null;
      HapticFeedback.heavyImpact();
      final atual = _tempoEx;
      if (mounted) {
        setState(() {
          _tempoRestante = 0;
          _tempoRodando = false;
        });
      }
      if (atual != null) {
        final tt = _treino;
        if (tt != null &&
            _i < tt.exercicios.length &&
            tt.exercicios[_i] == atual) {
          _proximaSerie(atual, _i >= tt.exercicios.length - 1);
        }
      }
      return true;
    }
    if (mounted) setState(() => _tempoRestante = restante);
    return false;
  }

  /// Inicia/pausa a contagem da série atual. Ao zerar, vibra, marca a série
  /// como feita e começa o descanso — o mesmo fluxo de tocar em
  /// "Próxima série". Começar a série encerra o descanso, se estiver ativo.
  void _alternarTempo() {
    final ex = _tempoEx;
    if (ex == null || _tempoTotal <= 0) return;
    if (_tempoRodando) {
      _sincronizarTempo();
      _timerTempo?.cancel();
      _fimTempo = null;
      setState(() => _tempoRodando = false);
      return;
    }
    if (_total > 0) _fecharDescanso();
    setState(() => _tempoRodando = true);
    _fimTempo = DateTime.now().add(Duration(seconds: _tempoRestante));
    _timerTempo = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) {
        t.cancel();
        return;
      }
      if (_sincronizarTempo()) t.cancel();
    });
  }

  /// Volta a contagem para a duração cheia da série.
  void _reiniciarTempo() {
    _timerTempo?.cancel();
    _fimTempo = null;
    setState(() {
      _tempoRestante = _tempoTotal;
      _tempoRodando = false;
    });
  }

  /// Ajusta a duração da série em [segundos] (passo de 5 s, entre 5 s e
  /// 10 min). Só vale para a sessão — não muda o treino salvo.
  void _ajustarTempo(int segundos) {
    if (_tempoRodando || _tempoTotal <= 0) return;
    final novoTotal = (_tempoTotal + segundos).clamp(5, 600);
    setState(() {
      _tempoTotal = novoTotal;
      _tempoRestante = (_tempoRestante + segundos).clamp(5, novoTotal);
    });
  }

  /// Cartão do timer de execução, mostrado só para exercícios de tempo.
  Widget _cartaoTempoExecucao(Exercicio ex) {
    final pronto = _tempoEx == ex;
    final total = pronto ? _tempoTotal : duracaoTempo(ex);
    final restante = pronto ? _tempoRestante : total;
    final rodando = pronto && _tempoRodando;
    final pausado = pronto && !rodando && restante < total;
    return Card(
      color: Theme.of(context).colorScheme.surface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      margin: const EdgeInsets.only(top: 16),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.timer_outlined, color: kAmbar),
                const SizedBox(width: 8),
                const Text('Tempo da série',
                    style:
                        TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                const Spacer(),
                Text('${fmtMmSs(total)} por série',
                    style: const TextStyle(color: Colors.white54)),
              ],
            ),
            const SizedBox(height: 8),
            Center(
              child: Text(
                fmtMmSs(restante),
                style: const TextStyle(
                    fontSize: 64,
                    fontWeight: FontWeight.w900,
                    color: kAmbar,
                    height: 1.1),
              ),
            ),
            const SizedBox(height: 10),
            LinearProgressIndicator(
              value: total == 0 ? 0 : restante / total,
              color: kAmbar,
              backgroundColor: kBordaSutil,
              minHeight: 6,
              borderRadius: BorderRadius.circular(3),
            ),
            const SizedBox(height: 8),
            Text(
              rodando
                  ? 'Segurando… ao zerar, a série é marcada e o descanso começa.'
                  : (pausado
                      ? 'Pausado — toque em Retomar para continuar de onde parou.'
                      : 'Toque em Iniciar e segure até zerar.'),
              style: const TextStyle(color: Colors.white54),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                IconButton(
                  onPressed: rodando ? null : () => _ajustarTempo(-5),
                  icon: const Icon(Icons.remove),
                  tooltip: 'Diminuir 5 segundos',
                ),
                Expanded(
                  child: FilledButton.icon(
                    onPressed: _alternarTempo,
                    icon: Icon(rodando ? Icons.pause : Icons.play_arrow),
                    label: Text(rodando
                        ? 'Pausar'
                        : (pausado ? 'Retomar' : 'Iniciar')),
                  ),
                ),
                IconButton(
                  onPressed: rodando ? null : () => _ajustarTempo(5),
                  icon: const Icon(Icons.add),
                  tooltip: 'Aumentar 5 segundos',
                ),
                const SizedBox(width: 4),
                OutlinedButton(
                  onPressed:
                      (!rodando && restante < total) ? _reiniciarTempo : null,
                  child: const Text('Reiniciar'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  /// Cartão do GPS da corrida (item 3): distância, tempo e ritmo ao vivo,
  /// e a rota desenhada no canvas (sem mapa, sem chave de API). O GPS só
  /// grava com o app aberto — se a tela bloquear, a gravação pausa junto.
  Widget _cartaoCorrida() {
    final c = _corrida;
    return Card(
      color: Theme.of(context).colorScheme.surface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      margin: const EdgeInsets.only(top: 16),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.route, color: kAmbar),
                const SizedBox(width: 8),
                const Text('GPS da corrida',
                    style:
                        TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                const Spacer(),
                Text(c.rodando ? 'Gravando...' : 'Parado',
                    style: TextStyle(
                        color: c.rodando ? kAmbar : Colors.white54)),
              ],
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                _statCorrida(fmtMmSs(c.decorrido.inSeconds), 'tempo'),
                _statCorrida(fmtKm(c.distanciaM), 'distância'),
                _statCorrida(fmtRitmo(c.segundosPorKm), 'ritmo'),
              ],
            ),
            const SizedBox(height: 12),
            Container(
              height: 160,
              width: double.infinity,
              decoration: BoxDecoration(
                color: kFundoApp,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: kBordaSutil),
              ),
              child: c.pontos.length < 2
                  ? const Center(
                      child: Text('A rota aparece aqui enquanto você corre.',
                          style: TextStyle(color: Colors.white54)),
                    )
                  : CustomPaint(
                      painter: _RotaPainter(c.pontos),
                      child: Container(),
                    ),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: FilledButton.icon(
                    onPressed: () async {
                      if (c.rodando) {
                        setState(() => c.parar());
                      } else {
                        final erro = await c.iniciar();
                        if (erro != null && mounted) aviso(context, erro);
                      }
                    },
                    icon: Icon(c.rodando ? Icons.stop : Icons.play_arrow),
                    label: Text(c.rodando ? 'Parar GPS' : 'Iniciar GPS'),
                  ),
                ),
                if (c.temDados) ...[
                  const SizedBox(width: 12),
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: _mostrarRota,
                      icon: const Icon(Icons.map),
                      label: const Text('Ver rota'),
                    ),
                  ),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _statCorrida(String valor, String rotulo) {
    return Expanded(
      child: Column(
        children: [
          Text(valor,
              style: const TextStyle(
                  fontSize: 18, fontWeight: FontWeight.w900, color: kAmbar)),
          const SizedBox(height: 2),
          Text(rotulo,
              style: const TextStyle(color: Colors.white54, fontSize: 12)),
        ],
      ),
    );
  }

  Future<void> _mostrarRota() async {
    final c = _corrida;
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: kFundoCard,
        title: const Text('Sua rota'),
        content: SizedBox(
          width: double.maxFinite,
          height: 320,
          child: CustomPaint(
            painter: _RotaPainter(c.pontos),
            child: Container(),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Fechar'),
          ),
        ],
      ),
    );
  }

  // ---------- Registro ----------

  bool _temProgresso() => _feitas.values.any((v) => v > 0);

  /// Registra a sessão no histórico e devolve os recordes batidos (para a
  /// comemoração). Lista vazia se não houve progresso ou recorde.
  Future<List<Recorde>> _registrar(Treino t) async {
    final itens = <SessaoItem>[];
    for (final ex in t.exercicios) {
      final f = _feitas[ex] ?? 0;
      if (f > 0) {
        itens.add(SessaoItem(nome: ex.nome, carga: ex.carga, series: f));
      }
    }
    if (itens.isEmpty) return [];
    // Recordes: comparar ANTES de adicionar a sessão ao histórico.
    final prs = appState.detectarRecordes(itens);
    final agora = DateTime.now().toIso8601String();
    appState.historico.add(Sessao(
      id: novoId(),
      data: agora,
      treinoId: t.id,
      treinoNome: t.dia,
      itens: itens,
      corridaResumo: _corrida.temDados ? _corrida.resumo : null,
    ));
    t.ultimoTreino = agora;
    await appState.salvar();
    await appState.limparSessaoAtiva();
    return prs;
  }

  Future<void> _finalizar(Treino t) async {
    if (!_temProgresso()) {
      final sair = await confirmar(
          context, 'Nenhuma série marcada', 'Sair sem registrar este treino?');
      if (sair) {
        await appState.limparSessaoAtiva();
        if (mounted) Navigator.pop(context);
      }
      return;
    }
    final prs = await _registrar(t);
    if (!mounted) return;
    if (prs.isNotEmpty) {
      await mostrarRecordes(context, prs);
      if (!mounted) return;
    } else {
      aviso(context,
          _corrida.temDados
              ? 'Treino concluído e registrado! Corrida: ${_corrida.resumo}.'
              : 'Treino concluído e registrado!');
    }
    Navigator.pop(context);
  }

  Future<void> _encerrar(Treino t) async {
    if (!_temProgresso()) {
      await appState.limparSessaoAtiva();
      if (mounted) Navigator.pop(context);
      return;
    }
    final r = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: kFundoCard,
        title: const Text('Encerrar treino?'),
        content: const Text(
            'Você já marcou algumas séries. Quer registrar no histórico?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, 'continuar'),
            child: const Text('Continuar'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, 'sair'),
            child: const Text('Sair sem registrar',
                style: TextStyle(color: Colors.white54)),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, 'registrar'),
            child: const Text('Registrar e sair'),
          ),
        ],
      ),
    );
    if (!mounted) return;
    if (r == 'sair') {
      await appState.limparSessaoAtiva();
      if (!mounted) return;
      Navigator.pop(context);
    } else if (r == 'registrar') {
      final prs = await _registrar(t);
      if (!mounted) return;
      if (prs.isNotEmpty) {
        await mostrarRecordes(context, prs);
        if (!mounted) return;
      } else {
        aviso(context, 'Treino registrado no histórico!');
      }
      Navigator.pop(context);
    }
  }

  // ---------- Interface ----------

  @override
  Widget build(BuildContext context) {
    final t = _treino;
    if (t == null || t.exercicios.isEmpty) {
      return Scaffold(
        appBar: AppBar(),
        body: const Center(child: Text('Este treino não tem exercícios.')),
      );
    }
    if (_i >= t.exercicios.length) _i = t.exercicios.length - 1;
    final ex = t.exercicios[_i];
    final totalEx = t.exercicios.length;
    final feitas = _feitas[ex] ?? 0;
    final ultimo = _i == totalEx - 1;
    final concluido = feitas >= ex.series;
    final ultima = appState.ultimaCarga(ex.nome);
    final tipo = appState.programaDe(t)?.tipo ?? 'Musculação';

    return Scaffold(
      appBar: AppBar(
        title: Text(t.dia),
        actions: [
          IconButton(
            icon: const Icon(Icons.swap_horiz),
            tooltip: 'Trocar exercício',
            onPressed: () => _trocar(t, ex),
          ),
          IconButton(
            icon: const Icon(Icons.close),
            tooltip: 'Encerrar treino',
            onPressed: () => _encerrar(t),
          ),
        ],
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                IconButton(
                  icon: const Icon(Icons.chevron_left),
                  tooltip: 'Exercício anterior',
                  onPressed: _i > 0 ? () => _ir(_i - 1) : null,
                ),
                Expanded(
                  child: Text(
                    'Exercício ${_i + 1} de $totalEx',
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: Colors.white54),
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.chevron_right),
                  tooltip: 'Próximo exercício',
                  onPressed: !ultimo ? () => _ir(_i + 1) : null,
                ),
              ],
            ),
            const SizedBox(height: 6),
            LinearProgressIndicator(value: (_i + 1) / totalEx),
            const SizedBox(height: 16),
            GestureDetector(
              onTap: () => mostrarImagemGrande(context, ex),
              child: AnimatedSwitcher(
                duration: const Duration(milliseconds: 350),
                transitionBuilder: (filho, animacao) => FadeTransition(
                  opacity: animacao,
                  child: filho,
                ),
                child: ClipRRect(
                  key: ValueKey(ex.nome),
                  borderRadius: BorderRadius.circular(20),
                  child: ExercicioVideo(
                    exercicio: ex,
                    altura: 280,
                    largura: double.infinity,
                    ajuste: BoxFit.contain,
                  ),
                ),
              ),
            ),
            const SizedBox(height: 16),
            Text(ex.nome,
                style: const TextStyle(fontSize: 24, fontWeight: FontWeight.bold)),
            const SizedBox(height: 4),
            Text(
              '${ex.series} séries × ${ex.repeticoes} repetições • descanso ${ex.descanso}s',
              style: const TextStyle(color: Colors.white70),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                if (tipo != 'Corrida')
                  ActionChip(
                    avatar: const Icon(Icons.fitness_center, size: 16),
                    label: Text(rotuloCarga(ex.carga, tipo)),
                    onPressed: () => _editarCarga(ex),
                  ),
                if (tipo != 'Corrida' && ultima != null && ultima != ex.carga)
                  Padding(
                    padding: const EdgeInsets.only(left: 10),
                    child: Text(
                      'última vez: ${fmtCarga(ultima)} kg',
                      style: const TextStyle(color: Colors.white38, fontSize: 12),
                    ),
                  ),
                const Spacer(),
                ActionChip(
                  avatar: const Icon(Icons.favorite,
                      size: 16, color: Colors.redAccent),
                  label: Text(FrequenciaCardiaca.ultimoBpm == null
                      ? 'Batimentos —'
                      : '${FrequenciaCardiaca.ultimoBpm} bpm'),
                  onPressed: _atualizarFc,
                ),
              ],
            ),
            if (tipo == 'Corrida') _cartaoCorrida(),
            const SizedBox(height: 20),
            // Número gigante da série atual (ex.: 2/4), no acento âmbar forja.
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text('$feitas/${ex.series}',
                    style: const TextStyle(
                        fontSize: 56,
                        fontWeight: FontWeight.w900,
                        color: kAmbar,
                        height: 1)),
                const SizedBox(width: 8),
                const Padding(
                  padding: EdgeInsets.only(bottom: 10),
                  child: Text('séries',
                      style: TextStyle(color: Colors.white54, fontSize: 16)),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 12,
              runSpacing: 12,
              children: List.generate(
                ex.series,
                (i) => bolinhaSerie(i, i < feitas, () => _marcarSerie(ex, i),
                    tamanho: 52),
              ),
            ),
            const SizedBox(height: 12),
            Text(
              concluido
                  ? 'Exercício concluído! Toque em "${ultimo ? 'Finalizar' : 'Próximo exercício'}" para continuar.'
                  : 'Série ${feitas + 1} de ${ex.series}: ao terminar, toque em "Próxima série" para iniciar o descanso.',
              style: TextStyle(
                  color: concluido ? kAmbar : Colors.white38),
            ),
            if (ehExercicioDeTempo(ex) && tipo != 'Corrida' && !concluido)
              _cartaoTempoExecucao(ex),
          ],
        ),
      ),
      bottomNavigationBar: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (_total > 0)
            BarraDescanso(
              nome: _nomeDescanso,
              restante: _restante,
              total: _total,
              comSafeArea: false,
              onMais: () => _iniciarDescanso(_restante + 15, _nomeDescanso,
                      serieAtual: _serieAtualDescanso,
                      serieTotal: _serieTotalDescanso,
                      proximo: _proximoDescanso),
              onFechar: _fecharDescanso,
              onPausar: _alternarPausaDescanso,
              pausado: _descansoPausado,
            ),
          Container(
            color: kFundoCard,
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
            child: SafeArea(
              top: false,
              child: Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: (feitas > 0 || _i > 0) ? () => _serieAnterior(ex) : null,
                      icon: Icon(feitas > 0 ? Icons.undo : Icons.skip_previous),
                      label: Text(feitas > 0 ? 'Série anterior' : 'Ex. anterior'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: !concluido
                          ? () => _proximaSerie(ex, ultimo)
                          : (ultimo ? () => _finalizar(t) : () => _ir(_i + 1)),
                      icon: Icon(!concluido
                          ? Icons.check
                          : (ultimo ? Icons.flag : Icons.skip_next)),
                      label: Text(!concluido
                          ? 'Próxima série'
                          : (ultimo ? 'Finalizar' : 'Próximo exercício')),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class TrocarExercicioScreen extends StatefulWidget {
  final Treino treino;
  final Exercicio exercicio;

  const TrocarExercicioScreen({
    super.key,
    required this.treino,
    required this.exercicio,
  });

  @override
  State<TrocarExercicioScreen> createState() => _TrocarExercicioScreenState();
}

class _TrocarExercicioScreenState extends State<TrocarExercicioScreen> {
  late bool _sem;
  late String _grupo;
  bool _carregando = false;
  List<Exercicio> _sugestoes = [];

  @override
  void initState() {
    super.initState();
    _sem = widget.treino.modoSem ||
        appState.equipamentos.contains('Nenhum — só peso do corpo');
    final detectado = grupoDe(widget.exercicio.nome);
    if (detectado != null) {
      _grupo = detectado;
    } else if (widget.treino.grupos.isNotEmpty &&
        kBiblioteca.containsKey(widget.treino.grupos.first)) {
      _grupo = widget.treino.grupos.first;
    } else {
      _grupo = kBiblioteca.keys.first;
    }
  }

  Exercicio _substituto(String nome, String? en) => Exercicio(
        nome: nome,
        nomeEn: (en == null || en.isEmpty) ? null : en,
        series: widget.exercicio.series,
        repeticoes: widget.exercicio.repeticoes,
        descanso: widget.exercicio.descanso,
        carga: 0,
      );

  Future<void> _pedirIa() async {
    if (!await garantirChave(context)) return;
    if (!mounted) return;
    setState(() => _carregando = true);
    try {
      final r = await IaService.sugerirTroca(
        dia: widget.treino,
        ex: widget.exercicio,
        semEquip: _sem,
        equipamentos: appState.equipamentos,
      );
      if (!mounted) return;
      if (r.isEmpty) {
        aviso(context, 'A IA não sugeriu nada. Tente de novo.');
      } else {
        setState(() => _sugestoes = r);
      }
    } catch (e) {
      if (mounted) aviso(context, mensagemErro(e));
    } finally {
      if (mounted) setState(() => _carregando = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final atual = normalizar(widget.exercicio.nome);
    // Filtro por equipamentos marcados (opcional): lista vazia = sem filtro.
    final lista = (kBiblioteca[_grupo] ?? const <ExBib>[])
        .where((e) => normalizar(e.nome) != atual)
        .where((e) => !_sem || ehSemEquipamento(e.nome))
        .where((e) => exercicioCompativel(e.nome, e.en, appState.equipamentos))
        .toList();
    const titulo = TextStyle(
        fontSize: 16, fontWeight: FontWeight.bold, color: kAmbar);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Trocar exercício'),
        bottom: _carregando
            ? const PreferredSize(
                preferredSize: Size.fromHeight(3),
                child: LinearProgressIndicator(minHeight: 3),
              )
            : null,
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text('Trocando: ${widget.exercicio.nome}',
              style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          if (appState.equipamentos.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(
                'Filtrando pelos seus equipamentos: ${appState.equipamentos.join(', ')}',
                style: const TextStyle(color: kAmbar, fontSize: 12),
              ),
            ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Somente sem equipamentos'),
            subtitle: const Text(
              'Peso do corpo, sem barras, halteres ou máquinas',
              style: TextStyle(color: Colors.white54),
            ),
            value: _sem,
            onChanged: (v) => setState(() {
              _sem = v;
              _sugestoes = [];
            }),
          ),
          const Divider(height: 24),
          const Text('Sugestões da IA', style: titulo),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            onPressed: _carregando ? null : _pedirIa,
            icon: const Icon(Icons.auto_awesome),
            label: Text(_sugestoes.isEmpty
                ? 'Pedir sugestões à IA'
                : 'Pedir outras sugestões'),
          ),
          ..._sugestoes.map<Widget>((e) => ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(e.nome),
                subtitle: Text('${e.series} × ${e.repeticoes}',
                    style: const TextStyle(color: Colors.white38, fontSize: 12)),
                trailing: const Icon(Icons.swap_horiz, color: kAmbar),
                onTap: () => Navigator.pop(context, e),
              )),
          const Divider(height: 24),
          const Text('Da biblioteca', style: titulo),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: kBiblioteca.keys
                .map<Widget>((g) => ChoiceChip(
                      label: Text(g),
                      selected: g == _grupo,
                      onSelected: (_) => setState(() => _grupo = g),
                    ))
                .toList(),
          ),
          const SizedBox(height: 8),
          if (lista.isEmpty)
            const Padding(
              padding: EdgeInsets.all(8),
              child: Text(
                'Nenhum exercício sem equipamentos neste grupo na biblioteca. Peça sugestões à IA.',
                style: TextStyle(color: Colors.white54),
              ),
            )
          else
            ...lista.map<Widget>((e) => ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(e.nome),
                  subtitle: Text(e.en,
                      style: const TextStyle(color: Colors.white38, fontSize: 12)),
                  onTap: () => Navigator.pop(context, _substituto(e.nome, e.en)),
                )),
        ],
      ),
    );
  }
}

class ProgramaScreen extends StatefulWidget {
  final String programaId;
  const ProgramaScreen({super.key, required this.programaId});

  @override
  State<ProgramaScreen> createState() => _ProgramaScreenState();
}

class _ProgramaScreenState extends State<ProgramaScreen> {
  Programa? get _programa {
    for (final p in appState.programas) {
      if (p.id == widget.programaId) return p;
    }
    return null;
  }

  Future<void> _editarPrograma(Programa p) async {
    final info = await pedirInfoPrograma(context,
        titulo: 'Editar treino', nome: p.nome, tipo: p.tipo);
    if (info == null) return;
    p.nome = info.nome;
    p.tipo = info.tipo;
    await appState.salvar();
  }

  Future<void> _excluirPrograma(Programa p) async {
    final ok = await confirmar(context, 'Excluir treino',
        'Excluir "${p.nome}" e todos os seus dias? O histórico é mantido.');
    if (!ok) return;
    appState.programas.removeWhere((x) => x.id == p.id);
    await appState.salvar();
    if (mounted) Navigator.pop(context);
  }

  Future<void> _novoDia(Programa p) async {
    final letra = p.dias.length < 26
        ? String.fromCharCode(65 + p.dias.length)
        : '${p.dias.length + 1}';
    final nome = await pedirTexto(
      context,
      titulo: 'Nome do dia',
      inicial: 'Treino $letra',
      dica: 'Ex.: Treino $letra - Peito e Tríceps',
    );
    if (nome == null || nome.isEmpty || !mounted) return;
    var grupos = <String>[];
    if (p.tipo != 'Corrida') {
      final g = await escolherGrupos(context, titulo: 'O que vai treinar?');
      if (g == null || !mounted) return;
      grupos = g;
    }
    final t = Treino(id: novoId(), dia: nome, grupos: grupos, exercicios: []);
    p.dias.add(t);
    await appState.salvar();
    if (!mounted) return;
    Navigator.push(context,
        MaterialPageRoute(builder: (_) => TreinoScreen(treinoId: t.id)));
  }

  Future<void> _renomearDia(Treino t) async {
    final nome = await pedirTexto(context, titulo: 'Renomear dia', inicial: t.dia);
    if (nome == null || nome.isEmpty) return;
    t.dia = nome;
    await appState.salvar();
  }

  Future<void> _editarGrupos(Treino t) async {
    final g = await escolherGrupos(context,
        titulo: 'Grupos de ${t.dia}', inicial: t.grupos);
    if (g == null) return;
    t.grupos = g;
    await appState.salvar();
  }

  Future<void> _excluirDia(Programa p, Treino t) async {
    final ok = await confirmar(
        context, 'Excluir dia', 'Excluir "${t.dia}"? O histórico é mantido.');
    if (!ok) return;
    p.dias.removeWhere((x) => x.id == t.id);
    await appState.salvar();
  }

  void _iniciar(Treino t) {
    if (t.exercicios.isEmpty) {
      aviso(context, 'Adicione exercícios a este dia primeiro.');
      return;
    }
    Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => ModoTreinoScreen(treinoId: t.id)),
    );
  }

  Widget _cartaoDia(Programa p, Treino t, bool proximo) {
    var resumo = '${t.exercicios.length} exercícios';
    if (t.ultimoTreino != null) {
      resumo = '$resumo • último: ${fmtData(t.ultimoTreino)}';
    }
    return Card(
      color: Theme.of(context).colorScheme.surface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      margin: const EdgeInsets.only(bottom: 12),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: () => Navigator.push(
          context,
          MaterialPageRoute(builder: (_) => TreinoScreen(treinoId: t.id)),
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
                  if (proximo)
                    const Padding(
                      padding: EdgeInsets.only(right: 4),
                      child: Chip(
                        label: Text('PRÓXIMO',
                            style: TextStyle(
                                color: Colors.black,
                                fontSize: 11,
                                fontWeight: FontWeight.bold)),
                        backgroundColor: kAmbar,
                        visualDensity: VisualDensity.compact,
                      ),
                    ),
                  IconButton(
                    icon: const Icon(Icons.play_circle_fill,
                        color: kAmbar, size: 30),
                    tooltip: 'Iniciar treino',
                    onPressed: () => _iniciar(t),
                  ),
                  PopupMenuButton<String>(
                    onSelected: (v) {
                      if (v == 'renomear') {
                        _renomearDia(t);
                      } else if (v == 'grupos') {
                        _editarGrupos(t);
                      } else {
                        _excluirDia(p, t);
                      }
                    },
                    itemBuilder: (_) => const [
                      PopupMenuItem(value: 'renomear', child: Text('Renomear')),
                      PopupMenuItem(
                          value: 'grupos', child: Text('Editar grupos musculares')),
                      PopupMenuItem(value: 'excluir', child: Text('Excluir')),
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
                                  color: Colors.black, fontWeight: FontWeight.bold),
                            ),
                            backgroundColor: kAmbar,
                            visualDensity: VisualDensity.compact,
                          ))
                      .toList(),
                ),
              ],
              const SizedBox(height: 8),
              Text(resumo, style: const TextStyle(color: Colors.white54)),
              if (t.modoSem)
                const Padding(
                  padding: EdgeInsets.only(top: 6),
                  child: Text('Versão sem equipamentos ativa',
                      style: TextStyle(color: kAmbar, fontSize: 12)),
                ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: appState,
      builder: (context, _) {
        final p = _programa;
        if (p == null) {
          return Scaffold(
            appBar: AppBar(),
            body: const Center(child: Text('Treino não encontrado.')),
          );
        }
        final prox = p.proximoDia();
        return Scaffold(
          appBar: AppBar(
            title: Text(p.nome),
            actions: [
              PopupMenuButton<String>(
                onSelected: (v) {
                  if (v == 'editar') {
                    _editarPrograma(p);
                  } else {
                    _excluirPrograma(p);
                  }
                },
                itemBuilder: (_) => const [
                  PopupMenuItem(value: 'editar', child: Text('Editar nome e tipo')),
                  PopupMenuItem(value: 'excluir', child: Text('Excluir treino')),
                ],
              ),
            ],
          ),
          body: p.dias.isEmpty
              ? const Center(
                  child: Padding(
                    padding: EdgeInsets.all(24),
                    child: Text(
                      'Este treino ainda não tem dias.\nToque em "Adicionar dia" para criar o primeiro (ex.: Treino A).',
                      textAlign: TextAlign.center,
                    ),
                  ),
                )
              : ListView(
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 100),
                  children: p.dias
                      .map<Widget>((t) => _cartaoDia(
                          p, t, p.dias.length > 1 && prox != null && prox.id == t.id))
                      .toList(),
                ),
          floatingActionButton: FloatingActionButton.extended(
            backgroundColor: kAmbar,
            icon: const Icon(Icons.add, color: Colors.black),
            label: const Text(
              'Adicionar dia',
              style: TextStyle(color: Colors.black, fontWeight: FontWeight.bold),
            ),
            onPressed: () => _novoDia(p),
          ),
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

  @override
  void initState() {
    super.initState();
    Notificacoes.pedirPermissao();
  }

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
      final foto = await ImagePicker().pickImage(
          source: ImageSource.camera,
          imageQuality: 85,
          maxWidth: 1800,
          maxHeight: 1800);
      if (foto == null) return null;
      return _Arquivo(await foto.readAsBytes(), 'image/jpeg');
    }
    final r = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      // A Groq lê só imagens — PDF não entra (item 6: Gemini removido).
      allowedExtensions: const ['jpg', 'jpeg', 'png', 'webp'],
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
    List<Treino> dias = [];
    var falhou = false;
    try {
      dias = await IaService.lerPlanilha(arq.bytes, arq.mime);
    } catch (e) {
      falhou = true;
      if (mounted) aviso(context, mensagemErro(e));
    } finally {
      if (mounted) setState(() => _carregando = false);
    }
    if (falhou || !mounted) return;
    if (dias.isEmpty) {
      aviso(context, 'Não encontrei treinos nesse arquivo.');
      return;
    }

    final info = await pedirInfoPrograma(
      context,
      titulo: 'Como quer chamar este treino?',
      nome: 'Meu treino',
      cancelavel: false,
    );
    final nome = (info != null && info.nome.isNotEmpty) ? info.nome : 'Meu treino';
    final tipo = info?.tipo ?? 'Musculação';
    final programa = Programa(id: novoId(), nome: nome, tipo: tipo, dias: dias);
    appState.programas.add(programa);
    await appState.salvar();
    if (!mounted) return;
    aviso(context, 'Treino "$nome" adicionado com ${dias.length} dia(s)!');
  }

  /// Importação por OCR no aparelho: lê a foto com o ML Kit (sem nuvem,
  /// sem tokens, sem chave de API) e abre a prévia editável. Se nada for
  /// reconhecido, oferece tentar com a IA. Não pede chave de API.
  Future<void> _importarOcr(String origem) async {
    XFile? foto;
    try {
      foto = await ImagePicker().pickImage(
        source:
            origem == 'camera' ? ImageSource.camera : ImageSource.gallery,
        imageQuality: 90,
        maxWidth: 2400,
        maxHeight: 2400,
      );
    } catch (e) {
      if (mounted) aviso(context, 'Erro ao abrir a foto: $e');
      return;
    }
    if (foto == null || !mounted) return;
    setState(() => _carregando = true);
    ResultadoOcr? resultado;
    var erro = '';
    try {
      final linhas = await OcrPlanilha.reconhecerLinhas(foto.path);
      resultado = OcrPlanilha.parseTexto(linhas);
    } catch (e) {
      erro = '$e';
    } finally {
      if (mounted) setState(() => _carregando = false);
    }
    if (!mounted) return;
    if (resultado == null) {
      aviso(context, 'Não consegui ler a foto: $erro');
      return;
    }
    final res = resultado;
    final temExercicio = res.dias.any((d) => d.exercicios.isNotEmpty);
    if (!temExercicio) {
      final tentarIa = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          backgroundColor: kFundoCard,
          title: const Text('Não reconheci a planilha'),
          content: const Text(
              'Não achei nenhum exercício na foto. Pode estar torta, escura ou manuscrita. Quer tentar com a IA (Groq)?'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancelar',
                  style: TextStyle(color: Colors.white54)),
            ),
            TextButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Tentar com a IA'),
            ),
          ],
        ),
      );
      if (tentarIa == true && mounted) _importar('camera');
      return;
    }
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => PreviaOcrScreen(resultado: res)),
    );
  }

  Future<void> _criarManual() async {
    final info = await pedirInfoPrograma(context, titulo: 'Novo treino');
    if (info == null || !mounted) return;
    final p = Programa(id: novoId(), nome: info.nome, tipo: info.tipo, dias: []);
    appState.programas.add(p);
    await appState.salvar();
    if (!mounted) return;
    Navigator.push(context,
        MaterialPageRoute(builder: (_) => ProgramaScreen(programaId: p.id)));
  }

  Future<void> _editar(Programa p) async {
    final info = await pedirInfoPrograma(context,
        titulo: 'Editar treino', nome: p.nome, tipo: p.tipo);
    if (info == null) return;
    p.nome = info.nome;
    p.tipo = info.tipo;
    await appState.salvar();
  }

  Future<void> _excluir(Programa p) async {
    final ok = await confirmar(context, 'Excluir treino',
        'Excluir "${p.nome}" e todos os seus dias? O histórico é mantido.');
    if (!ok) return;
    appState.programas.removeWhere((x) => x.id == p.id);
    await appState.salvar();
  }

  void _iniciar(Treino t) {
    if (t.exercicios.isEmpty) {
      aviso(context, 'Adicione exercícios a este dia primeiro.');
      return;
    }
    Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => ModoTreinoScreen(treinoId: t.id)),
    );
  }

  void _menuNovo() {
    showModalBottomSheet(
      context: context,
      backgroundColor: kFundoCard,
      builder: (context) => Wrap(
        children: [
          ListTile(
            leading: const Icon(Icons.camera_alt, color: kAmbar),
            title: const Text('Tirar foto da planilha'),
            onTap: () {
              Navigator.pop(context);
              _importar('camera');
            },
          ),
          ListTile(
            leading: const Icon(Icons.picture_as_pdf, color: kAmbar),
            title: const Text('Carregar imagem'),
            onTap: () {
              Navigator.pop(context);
              _importar('file');
            },
          ),
          ListTile(
            leading: const Icon(Icons.document_scanner, color: kAmbar),
            title: const Text('Tirar foto (ler no celular)'),
            subtitle: const Text('Sem internet, sem IA na nuvem',
                style: TextStyle(color: Colors.white54, fontSize: 12)),
            onTap: () {
              Navigator.pop(context);
              _importarOcr('camera');
            },
          ),
          ListTile(
            leading: const Icon(Icons.photo_library, color: kAmbar),
            title: const Text('Carregar foto (ler no celular)'),
            subtitle: const Text('Sem internet, sem IA na nuvem',
                style: TextStyle(color: Colors.white54, fontSize: 12)),
            onTap: () {
              Navigator.pop(context);
              _importarOcr('galeria');
            },
          ),
          ListTile(
            leading: const Icon(Icons.auto_awesome, color: kAmbar),
            title: const Text('Gerar treino com IA'),
            onTap: () {
              Navigator.pop(context);
              abaAtual.value = 1;
            },
          ),
          ListTile(
            leading:
                const Icon(Icons.fitness_center, color: kAmbar),
            title: const Text('Treinos prontos (sem IA)'),
            onTap: () {
              Navigator.pop(context);
              Navigator.push(
                  context,
                  MaterialPageRoute(
                      builder: (_) => const CatalogoScreen()));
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

  Widget? _bannerSessao() {
    final s = appState.sessaoAtiva;
    if (s == null) return null;
    final quando = DateTime.tryParse('${s['quando']}');
    if (quando == null || DateTime.now().difference(quando).inHours >= 8) {
      return null;
    }
    Treino? alvo;
    for (final x in appState.todosTreinos) {
      if (x.id == s['treinoId']) alvo = x;
    }
    if (alvo == null) return null;
    final dia = alvo;
    return Card(
      color: kFundoCard,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: const BorderSide(color: kAmbar),
      ),
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Treino em andamento',
                style: TextStyle(
                    color: kAmbar, fontWeight: FontWeight.bold)),
            const SizedBox(height: 4),
            Text(dia.dia,
                style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: FilledButton.icon(
                    onPressed: () => _iniciar(dia),
                    icon: const Icon(Icons.play_arrow),
                    label: const Text('Continuar de onde parou'),
                  ),
                ),
                const SizedBox(width: 8),
                TextButton(
                  onPressed: () async {
                    await appState.limparSessaoAtiva();
                    if (mounted) setState(() {});
                  },
                  child: const Text('Descartar',
                      style: TextStyle(color: Colors.white54)),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  /// Treino de hoje: o próximo dia do primeiro programa com dias. Tudo
  /// calculado dos dados reais — nada fixo.
  Treino? _treinoDeHoje() {
    for (final p in appState.programas) {
      final d = p.proximoDia();
      if (d != null) return d;
    }
    return null;
  }

  /// Sessões registradas nesta semana (segunda a hoje).
  int _sessoesEstaSemana() {
    final agora = DateTime.now();
    final hoje = DateTime(agora.year, agora.month, agora.day);
    final segunda = hoje.subtract(Duration(days: agora.weekday - 1));
    var n = 0;
    for (final s in appState.historico) {
      final d = DateTime.tryParse(s.data);
      if (d != null && !d.isBefore(segunda)) n++;
    }
    return n;
  }

  /// Dias seguidos treinando (conta de hoje para trás; se não treinou hoje,
  /// começa de ontem).
  int _sequenciaDias() {
    final dias = <String>{};
    for (final s in appState.historico) {
      final d = DateTime.tryParse(s.data);
      if (d != null) {
        dias.add(DateTime(d.year, d.month, d.day).toIso8601String());
      }
    }
    if (dias.isEmpty) return 0;
    final agora = DateTime.now();
    var dia = DateTime(agora.year, agora.month, agora.day);
    if (!dias.contains(dia.toIso8601String())) {
      dia = dia.subtract(const Duration(days: 1));
    }
    var n = 0;
    while (dias.contains(dia.toIso8601String())) {
      n++;
      dia = dia.subtract(const Duration(days: 1));
    }
    return n;
  }

  /// Cartão do treino de hoje, com o botão grande para começar.
  Widget _cartaoHoje() {
    final dia = _treinoDeHoje();
    if (dia == null) return const SizedBox.shrink();
    final prog = appState.programaDe(dia);
    return Card(
      color: kFundoCard,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: const BorderSide(color: kAmbar, width: 1.5),
      ),
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('HOJE',
                style: TextStyle(
                    color: kAmbar, fontWeight: FontWeight.bold, fontSize: 12)),
            const SizedBox(height: 4),
            Text(dia.dia,
                style:
                    const TextStyle(fontSize: 22, fontWeight: FontWeight.bold)),
            const SizedBox(height: 2),
            Text(
                '${prog?.nome ?? ''} • ${dia.exercicios.length} exercícios',
                style: const TextStyle(color: Colors.white70)),
            const SizedBox(height: 12),
            if (dia.exercicios.isNotEmpty)
              ClipRRect(
                borderRadius: BorderRadius.circular(16),
                child: ExercicioVideo(
                  exercicio: dia.exercicios.first,
                  altura: 140,
                  largura: double.infinity,
                  ajuste: BoxFit.cover,
                ),
              ),
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: () => _iniciar(dia),
                icon: const Icon(Icons.play_arrow),
                label: const Text('Iniciar treino'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Semana, sequência e total — tudo dos dados reais do histórico.
  Widget _linhaEstatisticas() {
    final diaHoje = _treinoDeHoje();
    final progHoje = diaHoje == null ? null : appState.programaDe(diaHoje);
    final meta = progHoje?.dias.length ?? 0;
    final feitas = _sessoesEstaSemana();
    final sequencia = _sequenciaDias();
    Widget item(String valor, String rotulo, {bool destaque = false}) {
      return Expanded(
        child: Column(
          children: [
            Text(valor,
                style: TextStyle(
                    fontSize: 28,
                    fontWeight: FontWeight.w900,
                    color: destaque ? kAmbar : Colors.white)),
            const SizedBox(height: 2),
            Text(rotulo,
                textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.white54, fontSize: 12)),
          ],
        ),
      );
    }

    return Card(
      color: kFundoCard,
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 8),
        child: Row(
          children: [
            item(meta > 0 ? '$feitas/$meta' : '$feitas', 'esta semana',
                destaque: true),
            item('$sequencia',
                sequencia == 1 ? 'dia seguido' : 'dias seguidos'),
            item('${appState.historico.length}', 'treinos no total'),
          ],
        ),
      ),
    );
  }

  /// Recomendação do catálogo (item 8) na Home: o melhor programa para o
  /// perfil do aluno, com o motivo. Toque leva ao catálogo.
  Widget _cartaoRecomendado() {
    final recs = programasRecomendados();
    if (recs.isEmpty) return const SizedBox.shrink();
    final top = recs.first;
    final p = top.programa;
    return Card(
      color: kFundoCard,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: const BorderSide(color: kAmbar, width: 1.5),
      ),
      margin: const EdgeInsets.only(bottom: 16),
      child: InkWell(
        borderRadius: BorderRadius.circular(20),
        onTap: () => Navigator.push(
          context,
          MaterialPageRoute(builder: (_) => const CatalogoScreen()),
        ),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Row(
                children: [
                  Icon(Icons.star, color: kAmbar),
                  SizedBox(width: 6),
                  Text('Recomendado pra você',
                      style: TextStyle(
                          color: kAmbar, fontWeight: FontWeight.bold)),
                ],
              ),
              const SizedBox(height: 8),
              Text(p.nome,
                  style: const TextStyle(
                      fontSize: 18, fontWeight: FontWeight.bold)),
              const SizedBox(height: 4),
              Text(
                top.motivos.isEmpty
                    ? '${p.diasPorSemana} dias/semana • ~${p.duracaoMin} min por treino • ${p.nivel}'
                    : top.motivos.join(' • '),
                style: const TextStyle(color: Colors.white70),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Faixa da biblioteca (item 1): os grupos de exercícios com a contagem,
  /// para o app parecer cheio — são 177 exercícios. Toque leva à biblioteca.
  Widget _faixaBiblioteca() {
    final total =
        kBiblioteca.values.fold<int>(0, (t, l) => t + l.length);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const Text('Biblioteca',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
            const Spacer(),
            Text(
                '$total exercícios • ${kCatalogoTreinos.length} treinos prontos',
                style: const TextStyle(color: Colors.white54, fontSize: 12)),
          ],
        ),
        const SizedBox(height: 8),
        SizedBox(
          height: 40,
          child: ListView(
            scrollDirection: Axis.horizontal,
            children: kBiblioteca.entries.map<Widget>((e) {
              return Padding(
                padding: const EdgeInsets.only(right: 8),
                child: ActionChip(
                  label: Text('${e.key} • ${e.value.length}'),
                  onPressed: () => Navigator.push(
                    context,
                    MaterialPageRoute(
                        builder: (_) => const BibliotecaScreen()),
                  ),
                ),
              );
            }).toList(),
          ),
        ),
      ],
    );
  }

  Widget _vazio() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.fitness_center, size: 72, color: Colors.white24),
            const SizedBox(height: 16),
            const Text(
              'Nenhum treino ainda.',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 8),
            const Text(
              'Comece por um treino pronto — sem IA e sem internet — ou crie o seu do zero.',
              textAlign: TextAlign.center,
              style: TextStyle(color: Colors.white54),
            ),
            const SizedBox(height: 24),
            FilledButton.icon(
              onPressed: () => Navigator.push(
                  context,
                  MaterialPageRoute(
                      builder: (_) => const CatalogoScreen())),
              icon: const Icon(Icons.fitness_center),
              label: const Text('Ver treinos prontos'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _cartaoPrograma(Programa p) {
    final prox = p.proximoDia();
    final rotuloDias = p.dias.length == 1 ? 'dia' : 'dias';
    var resumo = '${p.dias.length} $rotuloDias';
    if (prox != null && p.dias.length > 1) {
      resumo = '$resumo • próximo: ${prox.dia}';
    }
    final ultimo = p.ultimoTreinoEm;
    return Card(
      color: Theme.of(context).colorScheme.surface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      margin: const EdgeInsets.only(bottom: 12),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: () => Navigator.push(
          context,
          MaterialPageRoute(builder: (_) => ProgramaScreen(programaId: p.id)),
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
                      p.nome,
                      style: const TextStyle(
                          fontSize: 20, fontWeight: FontWeight.bold),
                    ),
                  ),
                  if (prox != null)
                    IconButton(
                      icon: const Icon(Icons.play_circle_fill,
                          color: kAmbar, size: 30),
                      tooltip: 'Iniciar ${prox.dia}',
                      onPressed: () => _iniciar(prox),
                    ),
                  PopupMenuButton<String>(
                    onSelected: (v) {
                      if (v == 'editar') {
                        _editar(p);
                      } else {
                        _excluir(p);
                      }
                    },
                    itemBuilder: (_) => const [
                      PopupMenuItem(value: 'editar', child: Text('Editar nome e tipo')),
                      PopupMenuItem(value: 'excluir', child: Text('Excluir')),
                    ],
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Chip(
                label: Text(
                  p.tipo,
                  style: const TextStyle(
                      color: Colors.black, fontWeight: FontWeight.bold),
                ),
                backgroundColor: kAmbar,
                visualDensity: VisualDensity.compact,
              ),
              const SizedBox(height: 8),
              Text(resumo, style: const TextStyle(color: Colors.white70)),
              if (ultimo != null)
                Text('último treino: ${fmtData(ultimo)}',
                    style: const TextStyle(color: Colors.white38, fontSize: 12)),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: appState,
      builder: (context, _) {
        final programas = appState.programas;
        final banner = _bannerSessao();
        return Scaffold(
          appBar: AppBar(
            title: const Text(
              'Treino AI',
              style: TextStyle(fontWeight: FontWeight.bold, color: kAmbar),
            ),
            actions: [
              IconButton(
                icon: const Icon(Icons.person),
                tooltip: 'Meu perfil',
                onPressed: () => Navigator.push(context,
                    MaterialPageRoute(builder: (_) => const PerfilScreen())),
              ),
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
          body: programas.isEmpty
              ? _vazio()
              : ListView(
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 100),
                  children: [
                    if (banner != null) banner,
                    _cartaoHoje(),
                    const SizedBox(height: 12),
                    _linhaEstatisticas(),
                    const SizedBox(height: 16),
                    _cartaoRecomendado(),
                    _faixaBiblioteca(),
                    const SizedBox(height: 16),
                    const Text('Meus treinos',
                        style: TextStyle(
                            fontSize: 18, fontWeight: FontWeight.bold)),
                    const SizedBox(height: 12),
                    ...programas.asMap().entries.map<Widget>((e) =>
                        entradaAnimada(indice: e.key, filho: _cartaoPrograma(e.value))),
                  ],
                ),
          floatingActionButton: FloatingActionButton.extended(
            backgroundColor: kAmbar,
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

class GerarScreen extends StatefulWidget {
  const GerarScreen({super.key});

  @override
  State<GerarScreen> createState() => _GerarScreenState();
}

class _GerarScreenState extends State<GerarScreen> {
  String _modalidade = 'Musculação';
  String _objetivo = 'Hipertrofia';
  String _nivel = 'Iniciante';
  String _dias = '4';
  String _local = 'Academia completa';
  String _tempo = '60 min';
  final TextEditingController _obs = TextEditingController();
  final TextEditingController _nomePrograma = TextEditingController();
  bool _carregando = false;
  List<Treino>? _resultado;

  @override
  void initState() {
    super.initState();
    // Se o perfil já tem objetivo/nível, usa como padrão (sem travar nada).
    final pf = appState.perfil;
    if (pf.objetivo.isNotEmpty) _objetivo = pf.objetivo;
    if (pf.nivel.isNotEmpty) _nivel = pf.nivel;
  }

  @override
  void dispose() {
    _obs.dispose();
    _nomePrograma.dispose();
    super.dispose();
  }

  Widget _opcoes(String titulo, List<String> opcoes, String atual,
      void Function(String) aoMudar) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(titulo, style: const TextStyle(fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: opcoes
                .map<Widget>((o) => ChoiceChip(
                      label: Text(o),
                      selected: o == atual,
                      onSelected: (_) => setState(() => aoMudar(o)),
                    ))
                .toList(),
          ),
        ],
      ),
    );
  }

  /// Stepper para os dias de treino por semana (2 a 6), com o número grande.
  Widget _passosDias() {
    final atual = int.tryParse(_dias) ?? 4;
    Widget botao(IconData icone, VoidCallback? aoTocar) {
      return SizedBox(
        width: 52,
        height: 52,
        child: OutlinedButton(
          onPressed: aoTocar,
          style: OutlinedButton.styleFrom(
            padding: EdgeInsets.zero,
            shape: const CircleBorder(),
          ),
          child: Icon(icone),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('Dias de treino por semana',
              style: TextStyle(fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          Row(
            children: [
              botao(Icons.remove,
                  atual > 2 ? () => setState(() => _dias = '${atual - 1}') : null),
              const SizedBox(width: 16),
              Text('$atual',
                  style: const TextStyle(
                      fontSize: 40,
                      fontWeight: FontWeight.w900,
                      color: kAmbar,
                      height: 1)),
              const SizedBox(width: 8),
              const Text('dias / semana',
                  style: TextStyle(color: Colors.white54)),
              const Spacer(),
              botao(Icons.add,
                  atual < 6 ? () => setState(() => _dias = '${atual + 1}') : null),
            ],
          ),
        ],
      ),
    );
  }

  /// Controle segmentado para o tempo por treino.
  Widget _tempoSegmentado() {
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('Tempo por treino (min)',
              style: TextStyle(fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          SegmentedButton<String>(
            segments: const [
              ButtonSegment(value: '30 min', label: Text('30')),
              ButtonSegment(value: '45 min', label: Text('45')),
              ButtonSegment(value: '60 min', label: Text('60')),
              ButtonSegment(value: '90 min', label: Text('90')),
            ],
            selected: {_tempo},
            onSelectionChanged: (s) => setState(() => _tempo = s.first),
          ),
        ],
      ),
    );
  }

  Future<void> _gerar() async {
    if (!await garantirChave(context)) return;
    if (!mounted) return;
    setState(() => _carregando = true);
    try {
      final r = await IaService.gerarTreinos(
        modalidade: _modalidade,
        objetivo: _objetivo,
        nivel: _nivel,
        dias: int.parse(_dias),
        local: _local,
        minutos: int.parse(_tempo.split(' ').first),
        observacoes: _obs.text,
        perfil: appState.perfil,
        equipamentos: appState.equipamentos,
      );
      if (!mounted) return;
      if (r.isEmpty) {
        aviso(context, 'A IA não montou nenhum treino. Tente de novo.');
      } else {
        _nomePrograma.text = '$_modalidade • $_objetivo';
        setState(() => _resultado = r);
      }
    } catch (e) {
      if (mounted) aviso(context, mensagemErro(e));
    } finally {
      if (mounted) setState(() => _carregando = false);
    }
  }

  Future<void> _salvar() async {
    final r = _resultado;
    if (r == null) return;
    final nome = _nomePrograma.text.trim().isEmpty
        ? '$_modalidade • $_objetivo'
        : _nomePrograma.text.trim();
    appState.programas.add(
        Programa(id: novoId(), nome: nome, tipo: _modalidade, dias: r));
    await appState.salvar();
    if (!mounted) return;
    setState(() => _resultado = null);
    abaAtual.value = 0;
    aviso(context, 'Treino "$nome" salvo com ${r.length} dia(s)!');
  }

  Future<void> _trocarNaPrevia(Treino t, Exercicio ex) async {
    final novo = await Navigator.push<Exercicio>(
      context,
      MaterialPageRoute(
          builder: (_) => TrocarExercicioScreen(treino: t, exercicio: ex)),
    );
    if (novo == null || !mounted) return;
    setState(() {
      ex.nome = novo.nome;
      ex.nomeEn = novo.nomeEn;
      ex.series = novo.series;
      ex.repeticoes = novo.repeticoes;
      ex.descanso = novo.descanso;
      ex.carga = 0;
    });
  }

  void _removerNaPrevia(Treino t, Exercicio ex) {
    setState(() => t.exercicios.remove(ex));
  }

  Future<void> _editarNaPrevia(Treino t, Exercicio ex) async {
    final series = TextEditingController(text: '${ex.series}');
    final reps = TextEditingController(text: ex.repeticoes);
    final descanso = TextEditingController(text: '${ex.descanso}');
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: kFundoCard,
        title: Text(ex.nome),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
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
    if (ok != true || !mounted) return;
    setState(() {
      ex.series = paraInt(series.text, ex.series).clamp(1, 20).toInt();
      if (reps.text.trim().isNotEmpty) ex.repeticoes = reps.text.trim();
      ex.descanso = paraInt(descanso.text, ex.descanso).clamp(0, 600).toInt();
    });
  }

  Future<void> _adicionarNaPrevia(Treino t) async {
    final item = await escolherDaBiblioteca(context);
    if (item == null || !mounted) return;
    setState(() {
      t.exercicios.add(Exercicio(
        nome: item.nome,
        nomeEn: item.en.isEmpty ? null : item.en,
        series: 3,
        repeticoes: '10-12',
        descanso: 60,
        carga: 0,
      ));
    });
  }

  Widget _cartaoResultado(Treino t) {
    return Card(
      color: Theme.of(context).colorScheme.surface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(t.dia,
                style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
            const SizedBox(height: 8),
            ...t.exercicios.map<Widget>((e) => Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                            '• ${e.nome} — ${e.series} × ${e.repeticoes}',
                            style: const TextStyle(color: Colors.white70)),
                      ),
                      IconButton(
                        icon: const Icon(Icons.swap_horiz,
                            color: kAmbar, size: 20),
                        tooltip: 'Trocar exercício',
                        visualDensity: VisualDensity.compact,
                        onPressed: () => _trocarNaPrevia(t, e),
                      ),
                      IconButton(
                        icon: const Icon(Icons.edit_outlined, size: 20),
                        tooltip: 'Editar séries/reps',
                        visualDensity: VisualDensity.compact,
                        onPressed: () => _editarNaPrevia(t, e),
                      ),
                      IconButton(
                        icon: const Icon(Icons.delete_outline,
                            color: Colors.redAccent, size: 20),
                        tooltip: 'Remover exercício',
                        visualDensity: VisualDensity.compact,
                        onPressed: () => _removerNaPrevia(t, e),
                      ),
                    ],
                  ),
                )),
            const SizedBox(height: 4),
            TextButton.icon(
              onPressed: () => _adicionarNaPrevia(t),
              icon: const Icon(Icons.add, size: 18),
              label: const Text('Adicionar exercício'),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final r = _resultado;
    return Scaffold(
      appBar: AppBar(
        title: const Text(
          'Gerar treino com IA',
          style: TextStyle(fontWeight: FontWeight.bold, color: kAmbar),
        ),
        bottom: _carregando
            ? const PreferredSize(
                preferredSize: Size.fromHeight(3),
                child: LinearProgressIndicator(minHeight: 3),
              )
            : null,
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (r == null) ...[
            OutlinedButton.icon(
              onPressed: () => Navigator.push(context,
                  MaterialPageRoute(builder: (_) => const PerfilScreen())),
              icon: const Icon(Icons.person),
              label: Text(appState.perfil.preenchido
                  ? 'Meu perfil preenchido — tocar para editar'
                  : 'Meu perfil e equipamentos (opcional)'),
            ),
            if (appState.perfil.preenchido) ...[
              const SizedBox(height: 8),
              Text(
                appState.perfil.descricaoParaIa(),
                style: const TextStyle(color: Colors.white54, fontSize: 12),
              ),
            ],
            if (appState.equipamentos.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(
                'Equipamentos: ${appState.equipamentos.join(', ')}',
                style: const TextStyle(color: kAmbar, fontSize: 12),
              ),
            ],
            const SizedBox(height: 16),
            _opcoes('Modalidade', ['Musculação', 'Calistenia', 'Corrida'],
                _modalidade, (v) => _modalidade = v),
            _opcoes('Objetivo',
                ['Hipertrofia', 'Emagrecimento', 'Força', 'Condicionamento'],
                _objetivo, (v) => _objetivo = v),
            _opcoes('Nível', ['Iniciante', 'Intermediário', 'Avançado'], _nivel,
                (v) => _nivel = v),
            _passosDias(),
            _opcoes(
                'Onde você treina',
                [
                  'Academia completa',
                  'Só halteres',
                  'Sem equipamentos',
                  'Parque (barras)',
                  'Rua / esteira'
                ],
                _local,
                (v) => _local = v),
            _tempoSegmentado(),
            TextField(
              controller: _obs,
              maxLines: 3,
              decoration: const InputDecoration(
                labelText: 'Observações (opcional)',
                hintText: 'Ex.: dor no joelho, quero focar em glúteos...',
              ),
            ),
            const SizedBox(height: 20),
            FilledButton.icon(
              onPressed: _carregando ? null : _gerar,
              icon: const Icon(Icons.auto_awesome),
              label: Text(_carregando ? 'Gerando...' : 'Gerar treino'),
              style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
            ),
            const SizedBox(height: 12),
            OutlinedButton.icon(
              onPressed: () => Navigator.push(
                  context,
                  MaterialPageRoute(
                      builder: (_) => const CatalogoScreen())),
              icon: const Icon(Icons.fitness_center),
              label: const Text('Ver treinos prontos (sem IA)'),
              style: OutlinedButton.styleFrom(
                  minimumSize: const Size.fromHeight(52)),
            ),
          ] else ...[
            const Text(
              'Treino gerado pela IA. Revise e ajuste conforme sua condição física; se tiver lesões ou dúvidas, consulte um profissional.',
              style: TextStyle(color: Colors.white54),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _nomePrograma,
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(labelText: 'Nome do treino'),
            ),
            const SizedBox(height: 12),
            AnimatedSwitcher(
              duration: const Duration(milliseconds: 300),
              child: Column(
                key: ValueKey(r.map((t) => t.exercicios.length).join('-')),
                children: r.map<Widget>(_cartaoResultado).toList(),
              ),
            ),
            const SizedBox(height: 8),
            FilledButton.icon(
              onPressed: _salvar,
              icon: const Icon(Icons.save),
              label: const Text('Salvar nos meus treinos'),
              style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
            ),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: _carregando ? null : _gerar,
              icon: const Icon(Icons.refresh),
              label: const Text('Gerar de novo'),
            ),
            const SizedBox(height: 8),
            TextButton(
              onPressed: () => setState(() => _resultado = null),
              child: const Text('Voltar e mudar opções'),
            ),
          ],
        ],
      ),
    );
  }
}

/// Catálogo de treinos prontos: funciona sem IA, sem internet e sem custo
/// de API. O aluno escolhe um programa, vê os dias e exercícios e toca em
/// "Usar este treino" — o app faz uma cópia para os treinos dele.
class CatalogoScreen extends StatefulWidget {
  const CatalogoScreen({super.key});

  @override
  State<CatalogoScreen> createState() => _CatalogoScreenState();
}

class _CatalogoScreenState extends State<CatalogoScreen> {
  String _objetivo = 'Todos';
  String _nivel = 'Todos';
  bool _soMeuEquipamento = false;

  Widget _filtro(String titulo, List<String> opcoes, String atual,
      void Function(String) aoMudar) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(titulo, style: const TextStyle(fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: opcoes
                .map<Widget>((o) => ChoiceChip(
                      label: Text(o),
                      selected: o == atual,
                      onSelected: (_) => setState(() => aoMudar(o)),
                    ))
                .toList(),
          ),
        ],
      ),
    );
  }

  List<ProgramaPronto> get _filtrados {
    return kCatalogoTreinos.where((p) {
      if (_objetivo != 'Todos' && p.objetivo != _objetivo) return false;
      if (_nivel != 'Todos' && p.nivel != _nivel) return false;
      if (_soMeuEquipamento && !programaCompativel(p)) return false;
      return true;
    }).toList();
  }

  Future<void> _mudarDias(int delta) async {
    final novo = (appState.diasDesejados + delta).clamp(1, 7);
    await appState.salvarRecomendacao(novo, appState.minutosDesejados);
    setState(() {});
  }

  Future<void> _mudarMinutos(int minutos) async {
    await appState.salvarRecomendacao(appState.diasDesejados, minutos);
    setState(() {});
  }

  /// Recomendação do catálogo (item 8): o programa com melhor
  /// compatibilidade com o perfil, com o motivo, e as próximas opções.
  Widget _secaoRecomendado() {
    final recs = programasRecomendados();
    final perfilPreenchido = appState.perfil.objetivo.isNotEmpty ||
        appState.perfil.nivel.isNotEmpty;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('Recomendado pra você',
            style: TextStyle(
                fontSize: 18, fontWeight: FontWeight.bold, color: kAmbar)),
        const SizedBox(height: 8),
        if (!perfilPreenchido)
          Card(
            color: kFundoCard,
            margin: EdgeInsets.zero,
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Preencha seu perfil (objetivo e nível) para receber uma recomendação sob medida — sem IA, só compatibilidade.',
                    style: TextStyle(color: Colors.white70),
                  ),
                  const SizedBox(height: 12),
                  OutlinedButton.icon(
                    onPressed: () => Navigator.push(
                        context,
                        MaterialPageRoute(
                            builder: (_) => const PerfilScreen())),
                    icon: const Icon(Icons.person),
                    label: const Text('Preencher perfil'),
                  ),
                ],
              ),
            ),
          )
        else if (recs.isEmpty)
          const Text(
            'Nenhum treino pronto combina com seu equipamento marcado.',
            style: TextStyle(color: Colors.white54),
          )
        else ...[
          _cartaoRecomendado(recs.first),
          if (recs.length > 1) ...[
            const SizedBox(height: 12),
            const Text('Outras opções',
                style:
                    TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
            const SizedBox(height: 8),
            ...recs.skip(1).take(2).map<Widget>(
                (r) => _cartaoProgramaPronto(r.programa)),
          ],
        ],
        const SizedBox(height: 12),
        Row(
          children: [
            const Text('Dias por semana:',
                style: TextStyle(fontWeight: FontWeight.bold)),
            IconButton(
              onPressed: appState.diasDesejados > 1 ? () => _mudarDias(-1) : null,
              icon: const Icon(Icons.remove),
              tooltip: 'Menos um dia',
            ),
            Text('${appState.diasDesejados}',
                style: const TextStyle(
                    fontSize: 20, fontWeight: FontWeight.w900, color: kAmbar)),
            IconButton(
              onPressed: appState.diasDesejados < 7 ? () => _mudarDias(1) : null,
              icon: const Icon(Icons.add),
              tooltip: 'Mais um dia',
            ),
            const Spacer(),
            const Text('Minutos:',
                style: TextStyle(fontWeight: FontWeight.bold)),
            const SizedBox(width: 8),
            DropdownButton<int>(
              value: appState.minutosDesejados,
              dropdownColor: kFundoCard,
              items: [30, 45, 60, 90]
                  .map((m) => DropdownMenuItem(value: m, child: Text('$m')))
                  .toList(),
              onChanged: (v) {
                if (v != null) _mudarMinutos(v);
              },
            ),
          ],
        ),
      ],
    );
  }

  Widget _cartaoRecomendado(PontuacaoPrograma r) {
    final p = r.programa;
    return Card(
      color: kFundoCard,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: const BorderSide(color: kAmbar, width: 1.5),
      ),
      margin: EdgeInsets.zero,
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: () => Navigator.push(
          context,
          MaterialPageRoute(
              builder: (_) => CatalogoDetalheScreen(programa: p)),
        ),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Row(
                children: [
                  Icon(Icons.star, color: kAmbar),
                  SizedBox(width: 6),
                  Text('Melhor compatibilidade',
                      style: TextStyle(
                          color: kAmbar, fontWeight: FontWeight.bold)),
                ],
              ),
              const SizedBox(height: 8),
              Text(p.nome,
                  style: const TextStyle(
                      fontSize: 20, fontWeight: FontWeight.bold)),
              const SizedBox(height: 4),
              Text(p.descricao,
                  style: const TextStyle(color: Colors.white70)),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: r.motivos
                    .map<Widget>((m) => Chip(
                          label: Text(m,
                              style: const TextStyle(fontSize: 12)),
                          visualDensity: VisualDensity.compact,
                        ))
                    .toList(),
              ),
              const SizedBox(height: 8),
              Text(
                '${p.diasPorSemana} dias/semana • ~${p.duracaoMin} min por treino • ${p.nivel}',
                style: const TextStyle(color: Colors.white70),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _cartaoProgramaPronto(ProgramaPronto p) {
    final diasTxt = p.diasPorSemana == 1 ? 'dia' : 'dias';
    return Card(
      color: Theme.of(context).colorScheme.surface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      margin: const EdgeInsets.only(bottom: 12),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: () => Navigator.push(
          context,
          MaterialPageRoute(
              builder: (_) => CatalogoDetalheScreen(programa: p)),
        ),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                p.nome,
                style:
                    const TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 4),
              Text(p.descricao,
                  style: const TextStyle(color: Colors.white70)),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  Chip(
                    label: Text(
                      p.nivel,
                      style: const TextStyle(
                          color: Colors.black, fontWeight: FontWeight.bold),
                    ),
                    backgroundColor: kAmbar,
                    visualDensity: VisualDensity.compact,
                  ),
                  Chip(
                    label: Text(p.objetivo),
                    visualDensity: VisualDensity.compact,
                  ),
                  Chip(
                    label: Text(p.tipo),
                    visualDensity: VisualDensity.compact,
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Text(
                '${p.diasPorSemana} $diasTxt/semana • ~${p.duracaoMin} min por treino',
                style: const TextStyle(color: Colors.white70),
              ),
              Text(
                'Equipamento: ${p.equipamentosRotulo}',
                style: const TextStyle(color: Colors.white54, fontSize: 12),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final programas = _filtrados;
    final temEquipamentoMarcado = appState.equipamentos.isNotEmpty;
    return Scaffold(
      appBar: AppBar(
        title: const Text(
          'Treinos prontos',
          style:
              TextStyle(fontWeight: FontWeight.bold, color: kAmbar),
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const Text(
            'Programas prontos para usar, sem IA e sem internet. Escolha um, revise os dias e toque em "Usar este treino" — uma cópia vai para Meus Treinos e você edita à vontade.',
            style: TextStyle(color: Colors.white54),
          ),
          const SizedBox(height: 16),
          _secaoRecomendado(),
          const SizedBox(height: 16),
          _filtro('Objetivo',
              ['Todos', 'Hipertrofia', 'Força', 'Resistência', 'Emagrecimento'],
              _objetivo, (v) => _objetivo = v),
          _filtro('Nível', ['Todos', 'Iniciante', 'Intermediário', 'Avançado'],
              _nivel, (v) => _nivel = v),
          if (temEquipamentoMarcado)
            SwitchListTile(
              title: const Text(
                  'Só os que posso fazer com meu equipamento',
                  style: TextStyle(fontSize: 14)),
              subtitle: Text(
                'Equipamentos marcados: ${appState.equipamentos.join(', ')}',
                style: const TextStyle(color: Colors.white54, fontSize: 12),
              ),
              value: _soMeuEquipamento,
              onChanged: (v) => setState(() => _soMeuEquipamento = v),
              contentPadding: EdgeInsets.zero,
            ),
          const SizedBox(height: 8),
          if (programas.isEmpty)
            const Padding(
              padding: EdgeInsets.only(top: 32),
              child: Text(
                'Nenhum treino pronto combina com esses filtros.',
                textAlign: TextAlign.center,
                style: TextStyle(color: Colors.white54),
              ),
            )
          else
            ...programas.map<Widget>(_cartaoProgramaPronto),
        ],
      ),
    );
  }
}

/// Prévia de um programa pronto: dias com exercícios e o botão para copiar
/// o programa para os treinos do aluno.
class CatalogoDetalheScreen extends StatefulWidget {
  final ProgramaPronto programa;
  const CatalogoDetalheScreen({super.key, required this.programa});

  @override
  State<CatalogoDetalheScreen> createState() => _CatalogoDetalheScreenState();
}

class _CatalogoDetalheScreenState extends State<CatalogoDetalheScreen> {
  bool _salvando = false;

  Future<void> _usar() async {
    if (_salvando) return;
    setState(() => _salvando = true);
    final p = widget.programa.paraPrograma();
    appState.programas.add(p);
    await appState.salvar();
    if (!mounted) return;
    // O aviso vai pelo ScaffoldMessenger da raiz e sobrevive à navegação.
    aviso(context, 'Treino "${p.nome}" adicionado com ${p.dias.length} dia(s)!');
    abaAtual.value = 0;
    Navigator.of(context).popUntil((route) => route.isFirst);
  }

  Widget _cartaoDia(Treino t) {
    return Card(
      color: Theme.of(context).colorScheme.surface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(t.dia,
                style:
                    const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
            const SizedBox(height: 8),
            ...t.exercicios.map<Widget>((e) => Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  child: Text(
                    '• ${e.nome} — ${e.series} × ${e.repeticoes}'
                    '${e.descanso > 0 ? ' (descanso ${e.descanso} s)' : ''}',
                    style: const TextStyle(color: Colors.white70),
                  ),
                )),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.programa;
    final diasTxt = p.diasPorSemana == 1 ? 'dia' : 'dias';
    return Scaffold(
      appBar: AppBar(
        title: Text(
          p.nome,
          style: const TextStyle(
              fontWeight: FontWeight.bold, color: kAmbar),
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text(p.descricao, style: const TextStyle(color: Colors.white70)),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              Chip(
                label: Text(
                  p.nivel,
                  style: const TextStyle(
                      color: Colors.black, fontWeight: FontWeight.bold),
                ),
                backgroundColor: kAmbar,
                visualDensity: VisualDensity.compact,
              ),
              Chip(label: Text(p.objetivo), visualDensity: VisualDensity.compact),
              Chip(label: Text(p.tipo), visualDensity: VisualDensity.compact),
            ],
          ),
          const SizedBox(height: 12),
          Text(
            '${p.diasPorSemana} $diasTxt/semana • ~${p.duracaoMin} min por treino',
            style: const TextStyle(color: Colors.white70),
          ),
          Text(
            'Equipamento: ${p.equipamentosRotulo}',
            style: const TextStyle(color: Colors.white54, fontSize: 12),
          ),
          const SizedBox(height: 12),
          const Text(
            'Revise os exercícios conforme sua condição física; se tiver lesões ou dúvidas, consulte um profissional.',
            style: TextStyle(color: Colors.white54),
          ),
          const SizedBox(height: 16),
          ...p.dias.map<Widget>(_cartaoDia),
          const SizedBox(height: 8),
          FilledButton.icon(
            onPressed: _salvando ? null : _usar,
            icon: const Icon(Icons.save),
            label: Text(_salvando ? 'Adicionando...' : 'Usar este treino'),
            style:
                FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
          ),
          const SizedBox(height: 8),
          const Text(
            'Uma cópia vai para Meus Treinos — o catálogo não muda e você edita a cópia à vontade.',
            textAlign: TextAlign.center,
            style: TextStyle(color: Colors.white54, fontSize: 12),
          ),
        ],
      ),
    );
  }
}

/// Um ponto do gráfico de evolução (data + valor).
class _PontoGrafico {
  final DateTime data;
  final double valor;
  const _PontoGrafico(this.data, this.valor);
}

/// Gráfico de linha simples (CustomPainter, sem dependência nova).
/// Recebe pontos ordenados por data; com um só ponto, desenha só o ponto.
class _GraficoLinhaPainter extends CustomPainter {
  final List<_PontoGrafico> pontos;

  _GraficoLinhaPainter({required this.pontos});

  @override
  void paint(Canvas canvas, Size size) {
    if (pontos.isEmpty) return;
    const padL = 44.0, padR = 10.0, padT = 12.0, padB = 24.0;
    final w = size.width - padL - padR;
    final h = size.height - padT - padB;
    var minY = pontos.map((p) => p.valor).reduce((a, b) => a < b ? a : b);
    var maxY = pontos.map((p) => p.valor).reduce((a, b) => a > b ? a : b);
    if ((maxY - minY).abs() < 0.001) {
      minY -= 1;
      maxY += 1;
    }
    final folga = (maxY - minY) * 0.1;
    minY -= folga;
    maxY += folga;
    final inicio = pontos.first.data;
    final fim = pontos.last.data;
    var span = fim.difference(inicio).inMilliseconds.toDouble();
    if (span <= 0) span = 1;
    double px(DateTime d) =>
        padL + (d.difference(inicio).inMilliseconds / span) * w;
    double py(double v) => padT + h - ((v - minY) / (maxY - minY)) * h;

    void rotulo(String texto, Offset pos) {
      final tp = TextPainter(
        text: TextSpan(
            text: texto,
            style: const TextStyle(color: Colors.white54, fontSize: 10)),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, pos);
    }

    final grade = Paint()..color = Colors.white12..strokeWidth = 1;
    for (var i = 0; i <= 3; i++) {
      final v = minY + (maxY - minY) * i / 3;
      final y = py(v);
      canvas.drawLine(Offset(padL, y), Offset(size.width - padR, y), grade);
      rotulo(fmtCarga(v), Offset(4, y - 6));
    }
    String dd(DateTime d) =>
        '${d.day.toString().padLeft(2, '0')}/${d.month.toString().padLeft(2, '0')}';
    rotulo(dd(inicio), Offset(px(inicio) - 12, size.height - 16));
    if (fim != inicio) {
      rotulo(dd(fim), Offset(px(fim) - 26, size.height - 16));
    }

    final linha = Paint()
      ..color = kAmbar
      ..strokeWidth = 2.5
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;
    final caminho = Path();
    for (var i = 0; i < pontos.length; i++) {
      final o = Offset(px(pontos[i].data), py(pontos[i].valor));
      if (i == 0) {
        caminho.moveTo(o.dx, o.dy);
      } else {
        caminho.lineTo(o.dx, o.dy);
      }
    }
    canvas.drawPath(caminho, linha);
    final ponto = Paint()..color = kAmbar..style = PaintingStyle.fill;
    for (final p in pontos) {
      canvas.drawCircle(Offset(px(p.data), py(p.valor)), 4, ponto);
    }
  }

  @override
  bool shouldRepaint(covariant _GraficoLinhaPainter old) =>
      old.pontos != pontos;
}

/// Tela de evolução: recordes, gráfico por exercício, peso, medidas e fotos.
/// Tudo é calculado dos dados locais — nada sai do aparelho.
class EvolucaoScreen extends StatefulWidget {
  const EvolucaoScreen({super.key});

  @override
  State<EvolucaoScreen> createState() => _EvolucaoScreenState();
}

class _EvolucaoScreenState extends State<EvolucaoScreen> {
  String? _exercicioGrafico;
  // Arquivo de cada foto (null = registro existe mas o arquivo não está
  // mais no aparelho, ex.: backup importado após reinstalar).
  Map<String, File?> _arquivoPorId = {};

  @override
  void initState() {
    super.initState();
    _carregarArquivosFotos();
  }

  Future<void> _carregarArquivosFotos() async {
    final mapa = <String, File?>{};
    for (final f in appState.fotos) {
      mapa[f.id] =
          await appState.fotoExiste(f) ? await appState.arquivoFoto(f) : null;
    }
    if (mounted) setState(() => _arquivoPorId = mapa);
  }

  Widget _secao(String titulo) => Padding(
        padding: const EdgeInsets.only(top: 24, bottom: 8),
        child: Text(titulo,
            style: const TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.bold,
                color: kAmbar)),
      );

  Widget _cartao(Widget filho) => Card(
        color: kFundoCard,
        shape:
            RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        child: Padding(padding: const EdgeInsets.all(16), child: filho),
      );

  Widget _grafico(List<_PontoGrafico> pontos) {
    if (pontos.isEmpty) {
      return const SizedBox(
        height: 80,
        child: Center(
          child: Text('Sem dados suficientes para o gráfico.',
              style: TextStyle(color: Colors.white54)),
        ),
      );
    }
    return SizedBox(
      height: 200,
      width: double.infinity,
      child: CustomPaint(painter: _GraficoLinhaPainter(pontos: pontos)),
    );
  }

  // ---------- Peso ----------

  Future<void> _registrarPesagem() async {
    final atual =
        appState.pesagens.isEmpty ? appState.perfil.pesoKg : appState.pesagens.last.peso;
    final controller = TextEditingController(
        text: atual == null ? '' : fmtCarga(atual));
    final r = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: kFundoCard,
        title: const Text('Registrar pesagem'),
        content: TextField(
          controller: controller,
          autofocus: true,
          keyboardType:
              const TextInputType.numberWithOptions(decimal: true),
          decoration: const InputDecoration(
              hintText: 'Peso em kg', suffixText: 'kg'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancelar',
                style: TextStyle(color: Colors.white54)),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, controller.text.trim()),
            child: const Text('Salvar'),
          ),
        ],
      ),
    );
    if (r == null || !mounted) return;
    final v = double.tryParse(r.replaceAll(',', '.'));
    if (v == null || v <= 0 || v > 500) {
      aviso(context, 'Peso inválido. Use um valor em kg, ex.: 86,5.');
      return;
    }
    await appState.registrarPesagem(v);
    if (mounted) {
      setState(() {});
      aviso(context, 'Pesagem registrada: ${fmtCarga(v)} kg.');
    }
  }

  // ---------- Medidas ----------

  Future<void> _adicionarMedidas() async {
    final ctrls = {for (final c in kCamposMedida) c: TextEditingController()};
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: kFundoCard,
        title: const Text('Adicionar medidas'),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: kCamposMedida
              .map((c) => Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: TextField(
                      controller: ctrls[c],
                      keyboardType: const TextInputType.numberWithOptions(
                          decimal: true),
                      decoration: InputDecoration(
                          labelText: '$c (cm)', suffixText: 'cm'),
                    ),
                  ))
              .toList(),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancelar',
                style: TextStyle(color: Colors.white54)),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Salvar'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    double? ler(String c) {
      final v =
          double.tryParse((ctrls[c]?.text ?? '').replaceAll(',', '.'));
      return (v != null && v > 0 && v < 300) ? v : null;
    }

    final m = Medida(
      data: DateTime.now().toIso8601String(),
      peito: ler('Peito'),
      cintura: ler('Cintura'),
      braco: ler('Braço'),
      coxa: ler('Coxa'),
      quadril: ler('Quadril'),
    );
    if (!m.temAlguma) {
      aviso(context, 'Preencha ao menos uma medida.');
      return;
    }
    await appState.adicionarMedida(m);
    if (mounted) {
      setState(() {});
      aviso(context, 'Medidas registradas!');
    }
  }

  // ---------- Fotos ----------

  Future<void> _adicionarFoto() async {
    final origem = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: kFundoCard,
      builder: (context) => Wrap(
        children: [
          ListTile(
            leading: const Icon(Icons.camera_alt, color: kAmbar),
            title: const Text('Tirar foto'),
            onTap: () => Navigator.pop(context, 'camera'),
          ),
          ListTile(
            leading:
                const Icon(Icons.photo_library, color: kAmbar),
            title: const Text('Escolher da galeria'),
            onTap: () => Navigator.pop(context, 'galeria'),
          ),
        ],
      ),
    );
    if (origem == null || !mounted) return;
    XFile? foto;
    try {
      foto = await ImagePicker().pickImage(
        source:
            origem == 'camera' ? ImageSource.camera : ImageSource.gallery,
        imageQuality: 85,
        maxWidth: 1400,
        maxHeight: 1400,
      );
    } catch (_) {
      if (mounted) aviso(context, 'Não consegui abrir a câmera/galeria.');
      return;
    }
    if (foto == null || !mounted) return;
    try {
      final id = novoId();
      final dir = await appState.dirFotos();
      await File(foto.path).copy('${dir.path}/$id.jpg');
      appState.fotos.add(FotoEvolucao(
          id: id, data: DateTime.now().toIso8601String(), arquivo: '$id.jpg'));
      appState.fotos.sort((a, b) => a.data.compareTo(b.data));
      await appState.salvarEvolucao();
    } catch (_) {
      if (mounted) aviso(context, 'Não consegui salvar a foto.');
      return;
    }
    await _carregarArquivosFotos();
    if (mounted) aviso(context, 'Foto adicionada!');
  }

  void _verFoto(FotoEvolucao f) {
    final arq = _arquivoPorId[f.id];
    if (arq == null) return;
    final peso = appState.pesoNaData(f.data);
    showDialog<void>(
      context: context,
      builder: (context) => Dialog(
        backgroundColor: kFundoCard,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: Image.file(arq,
                    height: 320, width: double.infinity, fit: BoxFit.contain),
              ),
              const SizedBox(height: 8),
              Text(fmtDia(f.data),
                  style: const TextStyle(fontWeight: FontWeight.bold)),
              if (peso != null)
                Text('Peso: ${fmtCarga(peso)} kg',
                    style: const TextStyle(color: Colors.white54)),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _excluirFoto(FotoEvolucao f) async {
    final ok = await confirmar(
        context, 'Excluir foto', 'Excluir a foto de ${fmtDia(f.data)}?');
    if (!ok) return;
    await appState.removerFoto(f);
    await _carregarArquivosFotos();
  }

  Widget _fotoDropdown(String rotulo, FotoEvolucao valor,
      List<FotoEvolucao> opcoes, void Function(FotoEvolucao?) aoMudar) {
    return Row(
      children: [
        SizedBox(
          width: 64,
          child: Text(rotulo,
              style: const TextStyle(fontWeight: FontWeight.bold)),
        ),
        Expanded(
          child: DropdownButton<FotoEvolucao>(
            value: valor,
            isExpanded: true,
            items: opcoes
                .map((f) => DropdownMenuItem(
                    value: f, child: Text(fmtDia(f.data))))
                .toList(),
            onChanged: aoMudar,
          ),
        ),
      ],
    );
  }

  Widget _fotoComparacao(FotoEvolucao f) {
    final arq = _arquivoPorId[f.id];
    final peso = appState.pesoNaData(f.data);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (arq != null)
          ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child:
                Image.file(arq, height: 180, width: double.infinity, fit: BoxFit.cover),
          )
        else
          const SizedBox(
            height: 180,
            child: Center(
              child: Text('Arquivo não encontrado',
                  style: TextStyle(color: Colors.white54)),
            ),
          ),
        const SizedBox(height: 4),
        Text(fmtDia(f.data),
            style: const TextStyle(fontWeight: FontWeight.bold)),
        if (peso != null)
          Text('${fmtCarga(peso)} kg',
              style: const TextStyle(color: Colors.white54)),
      ],
    );
  }

  Future<void> _compararFotos() async {
    final comArquivo = appState.fotos
        .where((f) => _arquivoPorId[f.id] != null)
        .toList();
    if (comArquivo.length < 2) {
      aviso(context, 'Adicione ao menos duas fotos para comparar.');
      return;
    }
    var antes = comArquivo.first;
    var depois = comArquivo.last;
    await showDialog<void>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialog) => AlertDialog(
          backgroundColor: kFundoCard,
          title: const Text('Antes / Depois'),
          scrollable: true,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _fotoDropdown('Antes', antes, comArquivo,
                  (v) => setDialog(() => antes = v ?? antes)),
              const SizedBox(height: 8),
              _fotoDropdown('Depois', depois, comArquivo,
                  (v) => setDialog(() => depois = v ?? depois)),
              const SizedBox(height: 12),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(child: _fotoComparacao(antes)),
                  const SizedBox(width: 8),
                  Expanded(child: _fotoComparacao(depois)),
                ],
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Fechar'),
            ),
          ],
        ),
      ),
    );
  }

  // ---------- Tela ----------

  @override
  Widget build(BuildContext context) {
    final recs = appState.recordes;
    final nomes = recs.map((r) => r.nome).toList();
    final exGrafico = (_exercicioGrafico != null &&
            nomes.contains(_exercicioGrafico))
        ? _exercicioGrafico!
        : (nomes.isEmpty ? null : nomes.first);
    final serie = exGrafico == null
        ? <MapEntry<DateTime, double>>[]
        : appState.serieCargaPorDia(exGrafico);
    final pontosCarga = serie
        .map((e) => _PontoGrafico(e.key, e.value))
        .toList();
    final agora = DateTime.now();
    final volume = appState.volumeNoMes(agora);
    final pesagens = appState.pesagens;
    final pontosPeso = pesagens
        .map((p) => _PontoGrafico(
            DateTime.tryParse(p.data) ?? agora, p.peso))
        .toList();
    final faltando =
        appState.fotos.where((f) => _arquivoPorId[f.id] == null).length;

    return Scaffold(
      appBar: AppBar(title: const Text('Evolução')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          _cartao(
            Row(
              children: [
                Expanded(
                  child: _resumoItem('Treinos\n(30 dias)',
                      '${appState.sessoesUltimos30Dias}'),
                ),
                Expanded(
                  child: _resumoItem(
                      'Total de\ntreinos', '${appState.historico.length}'),
                ),
                Expanded(
                  child: _resumoItem('Volume no mês\n(carga × séries)',
                      '${fmtCarga(volume)} kg'),
                ),
              ],
            ),
          ),
          _secao('Meus recordes'),
          if (recs.isEmpty)
            const Text(
                'Nenhum recorde ainda — finalize um treino com carga para registrar o primeiro.',
                style: TextStyle(color: Colors.white54))
          else
            _cartao(
              Column(
                children: recs
                    .map((r) => ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: const Icon(Icons.emoji_events,
                              color: kAmbarDescanso),
                          title: Text(r.nome),
                          subtitle: Text(fmtDia(r.data)),
                          trailing: Text('${fmtCarga(r.carga)} kg',
                              style: const TextStyle(
                                  fontWeight: FontWeight.bold,
                                  color: kAmbar)),
                        ))
                    .toList(),
              ),
            ),
          _secao('Evolução por exercício'),
          if (nomes.isEmpty)
            const Text('Sem cargas no histórico ainda.',
                style: TextStyle(color: Colors.white54))
          else
            _cartao(
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  DropdownButton<String>(
                    value: exGrafico,
                    isExpanded: true,
                    items: nomes
                        .map((n) =>
                            DropdownMenuItem(value: n, child: Text(n)))
                        .toList(),
                    onChanged: (v) => setState(() => _exercicioGrafico = v),
                  ),
                  const SizedBox(height: 8),
                  _grafico(pontosCarga),
                  if (serie.length >= 2)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Text(
                        'De ${fmtCarga(serie.first.value)} kg para ${fmtCarga(serie.last.value)} kg '
                        '(${serie.last.value >= serie.first.value ? '+' : ''}${fmtCarga(serie.last.value - serie.first.value)} kg)',
                        style: const TextStyle(color: Colors.white70),
                      ),
                    ),
                ],
              ),
            ),
          _secao('Peso'),
          _cartao(
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        pesagens.isEmpty
                            ? 'Nenhuma pesagem registrada.'
                            : 'Último: ${fmtCarga(pesagens.last.peso)} kg em ${fmtDia(pesagens.last.data)}'
                                '${pesagens.length > 1 ? ' (${pesagens.last.peso >= pesagens.first.peso ? '+' : ''}${fmtCarga(pesagens.last.peso - pesagens.first.peso)} kg desde o início)' : ''}',
                        style: const TextStyle(fontWeight: FontWeight.bold),
                      ),
                    ),
                    FilledButton(
                      onPressed: _registrarPesagem,
                      child: const Text('Registrar'),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                _grafico(pontosPeso),
                if (pesagens.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  ...pesagens.reversed.take(5).map((p) => ListTile(
                        contentPadding: EdgeInsets.zero,
                        dense: true,
                        title: Text('${fmtCarga(p.peso)} kg'),
                        subtitle: Text(fmtDia(p.data)),
                        trailing: IconButton(
                          icon: const Icon(Icons.delete_outline,
                              color: Colors.white54),
                          onPressed: () async {
                            final ok = await confirmar(context,
                                'Excluir pesagem', 'Excluir a pesagem de ${fmtDia(p.data)}?');
                            if (ok) {
                              await appState.removerPesagem(p);
                              if (mounted) setState(() {});
                            }
                          },
                        ),
                      )),
                ],
              ],
            ),
          ),
          _secao('Medidas'),
          _cartao(
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ...kCamposMedida.map((c) => _linhaMedida(c)),
                const SizedBox(height: 12),
                FilledButton(
                  onPressed: _adicionarMedidas,
                  child: const Text('Adicionar medidas'),
                ),
                if (appState.medidas.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  ...appState.medidas.reversed.take(5).map((m) => ListTile(
                        contentPadding: EdgeInsets.zero,
                        dense: true,
                        title: Text(_resumoMedida(m)),
                        subtitle: Text(fmtDia(m.data)),
                        trailing: IconButton(
                          icon: const Icon(Icons.delete_outline,
                              color: Colors.white54),
                          onPressed: () async {
                            final ok = await confirmar(context,
                                'Excluir medidas', 'Excluir as medidas de ${fmtDia(m.data)}?');
                            if (ok) {
                              await appState.removerMedida(m);
                              if (mounted) setState(() {});
                            }
                          },
                        ),
                      )),
                ],
              ],
            ),
          ),
          _secao('Fotos — antes / depois'),
          if (faltando > 0)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(
                '$faltando foto(s) sem arquivo no aparelho (backup importado após reinstalar). Re-adicione as fotos para vê-las aqui.',
                style: const TextStyle(color: kAmbarDescanso),
              ),
            ),
          Row(
            children: [
              Expanded(
                child: FilledButton.icon(
                  onPressed: _adicionarFoto,
                  icon: const Icon(Icons.add_a_photo),
                  label: const Text('Adicionar foto'),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _compararFotos,
                  icon: const Icon(Icons.compare),
                  label: const Text('Comparar'),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          if (appState.fotos.isEmpty)
            const Text(
                'Nenhuma foto ainda. As fotos ficam só no seu celular — nada é enviado para nenhum lugar.',
                style: TextStyle(color: Colors.white54))
          else
            GridView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              gridDelegate:
                  const SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 3,
                crossAxisSpacing: 8,
                mainAxisSpacing: 8,
              ),
              itemCount: appState.fotos.length,
              itemBuilder: (context, i) {
                final f = appState.fotos[i];
                final arq = _arquivoPorId[f.id];
                if (arq == null) {
                  return Container(
                    decoration: BoxDecoration(
                      color: kFundoCard,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Center(
                      child: Text(fmtDia(f.data),
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                              color: Colors.white54, fontSize: 12)),
                    ),
                  );
                }
                return GestureDetector(
                  onTap: () => _verFoto(f),
                  onLongPress: () => _excluirFoto(f),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(12),
                    child: Image.file(arq, fit: BoxFit.cover),
                  ),
                );
              },
            ),
          const SizedBox(height: 24),
        ],
      ),
    );
  }

  Widget _resumoItem(String rotulo, String valor) {
    return Column(
      children: [
        Text(valor,
            style: const TextStyle(
                fontSize: 20,
                fontWeight: FontWeight.bold,
                color: kAmbar)),
        const SizedBox(height: 4),
        Text(rotulo,
            textAlign: TextAlign.center,
            style: const TextStyle(color: Colors.white54, fontSize: 12)),
      ],
    );
  }

  Widget _linhaMedida(String campo) {
    double? primeira, ultima;
    for (final m in appState.medidas) {
      final v = m.valorDe(campo);
      if (v == null) continue;
      primeira ??= v;
      ultima = v;
    }
    if (ultima == null) return const SizedBox.shrink();
    final delta = (primeira != null && primeira != ultima)
        ? ' (${ultima > primeira! ? '+' : ''}${fmtCarga(ultima - primeira!)} cm desde o início)'
        : '';
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Text('$campo: ${fmtCarga(ultima)} cm$delta'),
    );
  }

  String _resumoMedida(Medida m) {
    final partes = <String>[];
    for (final c in kCamposMedida) {
      final v = m.valorDe(c);
      if (v != null) partes.add('$c ${fmtCarga(v)}');
    }
    return partes.join(' · ');
  }
}

class MainShell extends StatelessWidget {
  const MainShell({super.key});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<int>(
      valueListenable: abaAtual,
      builder: (context, aba, _) {
        // Sem AnimatedSwitcher aqui de propósito: trocar a chave do
        // IndexedStack recriaria as telas e perderia o estado (ex.: o treino
        // gerado na aba "Gerar com IA" sumiria ao trocar de aba e voltar).
        return Scaffold(
          body: IndexedStack(
            index: aba,
            children: const [HomeScreen(), GerarScreen(), EvolucaoScreen()],
          ),
          bottomNavigationBar: NavigationBar(
            selectedIndex: aba,
            onDestinationSelected: (i) => abaAtual.value = i,
            destinations: const [
              NavigationDestination(
                  icon: Icon(Icons.fitness_center), label: 'Treinos'),
              NavigationDestination(
                  icon: Icon(Icons.auto_awesome), label: 'Gerar com IA'),
              NavigationDestination(
                  icon: Icon(Icons.trending_up), label: 'Evolução'),
            ],
          ),
        );
      },
    );
  }
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await appState.carregar();
  await Notificacoes.iniciar();
  ExDb.instance.garantir(); // baixa em segundo plano a base de imagens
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
        scaffoldBackgroundColor: kFundoApp,
        canvasColor: const Color(0xFF211D1C),
        primaryColor: kAmbar,
        colorScheme: const ColorScheme.dark(
          primary: kAmbar,
          onPrimary: Colors.black,
          secondary: kAmbar,
          onSecondary: Colors.black,
          surface: Color(0xFF211D1C),
          onSurface: Colors.white,
        ),
        fontFamily: 'Roboto',
        appBarTheme: const AppBarTheme(
          backgroundColor: kFundoApp,
          elevation: 0,
          titleTextStyle: TextStyle(
              fontSize: 20, fontWeight: FontWeight.bold, color: Colors.white),
        ),
        navigationBarTheme: NavigationBarThemeData(
          backgroundColor: kFundoApp,
          indicatorColor: kAmbar.withValues(alpha: 0.18),
          iconTheme: WidgetStateProperty.resolveWith(
              (states) => IconThemeData(
                  color: states.contains(WidgetState.selected)
                      ? kAmbar
                      : Colors.white54)),
          labelTextStyle: WidgetStateProperty.resolveWith((states) =>
              TextStyle(
                  color: states.contains(WidgetState.selected)
                      ? kAmbar
                      : Colors.white54,
                  fontWeight: states.contains(WidgetState.selected)
                      ? FontWeight.bold
                      : FontWeight.normal)),
        ),
        cardTheme: const CardThemeData(
          color: Color(0xFF211D1C),
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.all(Radius.circular(20)),
            side: BorderSide(color: kBordaSutil),
          ),
        ),
        // Transições mais suaves entre telas (item 1 — fluidez).
        pageTransitionsTheme: PageTransitionsTheme(
          builders: {
            TargetPlatform.android: FadeUpwardsPageTransitionsBuilder(),
            TargetPlatform.iOS: CupertinoPageTransitionsBuilder(),
          },
        ),
        dialogTheme: const DialogThemeData(
          backgroundColor: Color(0xFF211D1C),
          shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.all(Radius.circular(20))),
        ),
        snackBarTheme: const SnackBarThemeData(
          backgroundColor: Color(0xFF2A221E),
          contentTextStyle: TextStyle(color: Colors.white),
        ),
        filledButtonTheme: FilledButtonThemeData(
          style: FilledButton.styleFrom(
            backgroundColor: kAmbar,
            foregroundColor: Colors.black,
            minimumSize: const Size.fromHeight(56),
            textStyle:
                const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
            shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16)),
          ),
        ),
        outlinedButtonTheme: OutlinedButtonThemeData(
          style: OutlinedButton.styleFrom(
            foregroundColor: Colors.white,
            minimumSize: const Size.fromHeight(52),
            side: const BorderSide(color: kBordaSutil, width: 1.5),
            shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16)),
          ),
        ),
        textButtonTheme: TextButtonThemeData(
          style: TextButton.styleFrom(foregroundColor: kAmbar),
        ),
        segmentedButtonTheme: SegmentedButtonThemeData(
          style: ButtonStyle(
            backgroundColor: WidgetStateProperty.resolveWith((states) =>
                states.contains(WidgetState.selected)
                    ? kAmbar
                    : Colors.transparent),
            foregroundColor: WidgetStateProperty.resolveWith((states) =>
                states.contains(WidgetState.selected)
                    ? Colors.black
                    : Colors.white),
            side: WidgetStateProperty.all(
                const BorderSide(color: kBordaSutil)),
            shape: WidgetStateProperty.all(RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12))),
          ),
        ),
        chipTheme: ChipThemeData(
          backgroundColor: const Color(0xFF2A221E),
          selectedColor: kAmbar,
          labelStyle: const TextStyle(color: Colors.white),
          secondaryLabelStyle: const TextStyle(
              color: Colors.black, fontWeight: FontWeight.bold),
          checkmarkColor: Colors.black,
          shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12)),
          side: const BorderSide(color: kBordaSutil),
        ),
        checkboxTheme: CheckboxThemeData(
          fillColor: WidgetStateProperty.resolveWith((states) =>
              states.contains(WidgetState.selected)
                  ? kAmbar
                  : Colors.transparent),
          checkColor: WidgetStateProperty.all(Colors.black),
          side: const BorderSide(color: Colors.white38),
        ),
        inputDecorationTheme: InputDecorationTheme(
          filled: true,
          fillColor: const Color(0xFF211D1C),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: const BorderSide(color: kBordaSutil),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: const BorderSide(color: kBordaSutil),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: const BorderSide(color: kAmbar, width: 1.5),
          ),
        ),
        progressIndicatorTheme:
            const ProgressIndicatorThemeData(color: kAmbar),
        switchTheme: SwitchThemeData(
          thumbColor: WidgetStateProperty.resolveWith((states) =>
              states.contains(WidgetState.selected)
                  ? Colors.black
                  : Colors.white54),
          trackColor: WidgetStateProperty.resolveWith((states) =>
              states.contains(WidgetState.selected)
                  ? kAmbar
                  : const Color(0xFF3D322A)),
        ),
        dividerTheme: const DividerThemeData(color: kBordaSutil),
        bottomSheetTheme: const BottomSheetThemeData(
          backgroundColor: Color(0xFF211D1C),
        ),
      ),
      home: const MainShell(),
    );
  }
}
