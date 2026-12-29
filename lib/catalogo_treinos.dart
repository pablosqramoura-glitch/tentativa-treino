/// Catálogo de treinos prontos — funciona SEM IA, SEM internet e SEM custo
/// de API. Os programas são dados fixos do app: o aluno escolhe um, o app
/// faz uma CÓPIA para os treinos dele (ver [ProgramaPronto.paraPrograma]) e
/// o catálogo nunca muda. Cada exercício usa um nome que existe exatamente
/// em [kBiblioteca], para a imagem do exercício continuar funcionando.
///
/// Regras de equipamento: [ProgramaPronto.equipamentos] usa os mesmos nomes
/// de [kEquipamentos]. Lista vazia = só peso do corpo.

import 'main.dart';

/// Um programa pronto do catálogo.
class ProgramaPronto {
  final String id;
  final String nome;
  final String descricao;
  final String objetivo; // Hipertrofia, Força, Resistência, Emagrecimento
  final String nivel; // Iniciante, Intermediário, Avançado
  final String tipo; // Musculação, Calistenia, Corrida
  final int duracaoMin;
  final List<String> equipamentos; // nomes de kEquipamentos; vazio = só peso do corpo
  final List<Treino> dias;

  ProgramaPronto({
    required this.id,
    required this.nome,
    required this.descricao,
    required this.objetivo,
    required this.nivel,
    required this.tipo,
    required this.duracaoMin,
    required this.equipamentos,
    required this.dias,
  });

  int get diasPorSemana => dias.length;

  String get equipamentosRotulo =>
      equipamentos.isEmpty ? 'Só peso do corpo' : equipamentos.join(', ');

  /// Cópia profunda do programa, com ids novos, pronta para ir para
  /// [AppState.programas]. O aluno edita a cópia à vontade; o catálogo
  /// original nunca é alterado.
  Programa paraPrograma() {
    return Programa(
      id: novoId(),
      nome: nome,
      tipo: tipo,
      dias: dias
          .map((t) => Treino(
                id: novoId(),
                dia: t.dia,
                grupos: List<String>.from(t.grupos),
                exercicios: t.exercicios
                    .map((e) => Exercicio(
                          nome: e.nome,
                          series: e.series,
                          repeticoes: e.repeticoes,
                          descanso: e.descanso,
                          carga: 0,
                          nomeEn: e.nomeEn,
                        ))
                    .toList(),
              ))
          .toList(),
    );
  }
}

/// Monta um exercício do catálogo. O nome em inglês (para a imagem) é
/// resolvido na biblioteca; carga é sempre 0 (o aluno ajusta depois).
Exercicio _ex(String nome, int series, String repeticoes,
        [int descanso = 60]) =>
    Exercicio(
      nome: nome,
      series: series,
      repeticoes: repeticoes,
      descanso: descanso,
      carga: 0,
      nomeEn: enPorNomePt(nome),
    );

Treino _dia(String nome, List<String> grupos, List<Exercicio> exercicios) =>
    Treino(id: novoId(), dia: nome, grupos: grupos, exercicios: exercicios);

/// Equipamentos de academia usados pelos programas com peso/máquinas.
const _academia = ['Barra', 'Halteres', 'Máquinas', 'Polia/Crossover', 'Banco'];

final List<ProgramaPronto> kCatalogoTreinos = [
  ProgramaPronto(
    id: 'fullbody-iniciante',
    nome: 'Full-body iniciante',
    descricao:
        'O corpo inteiro em cada treino, 3x por semana. Ideal para quem está começando: poucos exercícios por grupo, cargas leves e bastante descanso.',
    objetivo: 'Hipertrofia',
    nivel: 'Iniciante',
    tipo: 'Musculação',
    duracaoMin: 50,
    equipamentos: _academia,
    dias: [
      _dia('Treino A — Full-body', [
        'Quadríceps',
        'Peito',
        'Costas',
        'Glúteos',
        'Ombros',
        'Bíceps',
        'Tríceps',
        'Abdômen'
      ], [
        _ex('Agachamento Goblet', 3, '10-12'),
        _ex('Supino Reto com Halteres', 3, '10-12'),
        _ex('Remada Unilateral com Halter', 3, '10-12'),
        _ex('Ponte de Glúteos', 3, '12'),
        _ex('Desenvolvimento com Halteres', 3, '10-12'),
        _ex('Rosca Alternada com Halteres', 2, '12', 45),
        _ex('Tríceps Coice', 2, '12', 45),
        _ex('Prancha', 3, '30 s', 45),
      ]),
      _dia('Treino B — Full-body', [
        'Quadríceps',
        'Peito',
        'Costas',
        'Posterior de Coxa',
        'Ombros',
        'Bíceps',
        'Tríceps',
        'Abdômen'
      ], [
        _ex('Leg Press 45°', 3, '12'),
        _ex('Crucifixo Reto com Halteres', 3, '12'),
        _ex('Puxada Frontal (Pulldown)', 3, '12'),
        _ex('Mesa Flexora', 3, '12'),
        _ex('Elevação Lateral', 3, '12', 45),
        _ex('Rosca Martelo', 2, '12', 45),
        _ex('Tríceps Corda', 2, '12', 45),
        _ex('Abdominal Crunch', 3, '15', 45),
      ]),
      _dia('Treino C — Full-body', [
        'Quadríceps',
        'Peito',
        'Costas',
        'Ombros',
        'Bíceps',
        'Tríceps',
        'Abdômen'
      ], [
        _ex('Agachamento Livre', 3, '10', 90),
        _ex('Supino Inclinado com Halteres', 3, '10'),
        _ex('Remada Sentada na Polia', 3, '12'),
        _ex('Cadeira Extensora', 3, '12'),
        _ex('Desenvolvimento Arnold', 3, '10'),
        _ex('Rosca Direta com Barra W', 2, '12', 45),
        _ex('Mergulho no Banco', 2, '12', 45),
        _ex('Elevação de Pernas Deitado', 3, '12', 45),
      ]),
    ],
  ),
  ProgramaPronto(
    id: 'fullbody-intermediario',
    nome: 'Full-body intermediário',
    descricao:
        'O corpo inteiro em cada treino, com mais volume e exercícios compostos com barra. Para quem já treina há alguns meses e quer progredir em tudo ao mesmo tempo.',
    objetivo: 'Hipertrofia',
    nivel: 'Intermediário',
    tipo: 'Musculação',
    duracaoMin: 60,
    equipamentos: _academia,
    dias: [
      _dia('Treino A — Full-body', [
        'Quadríceps',
        'Peito',
        'Costas',
        'Ombros',
        'Posterior de Coxa',
        'Bíceps',
        'Tríceps',
        'Abdômen'
      ], [
        _ex('Agachamento Livre', 4, '8-10', 90),
        _ex('Supino Reto com Barra', 4, '8-10', 90),
        _ex('Remada Curvada com Barra', 4, '8-10', 90),
        _ex('Desenvolvimento com Barra', 3, '10'),
        _ex('Stiff com Barra', 3, '10', 90),
        _ex('Rosca Direta com Barra', 3, '10'),
        _ex('Tríceps Testa', 3, '10'),
        _ex('Prancha', 3, '45 s', 45),
      ]),
      _dia('Treino B — Full-body', [
        'Quadríceps',
        'Peito',
        'Costas',
        'Posterior de Coxa',
        'Ombros',
        'Bíceps',
        'Tríceps',
        'Abdômen'
      ], [
        _ex('Leg Press 45°', 4, '10-12', 90),
        _ex('Supino Inclinado com Barra', 4, '8-10', 90),
        _ex('Puxada Frontal (Pulldown)', 4, '10'),
        _ex('Levantamento Terra Romeno', 3, '10', 90),
        _ex('Elevação Lateral', 3, '12', 45),
        _ex('Rosca Inclinada com Halteres', 3, '12', 45),
        _ex('Tríceps Pulley com Barra', 3, '12', 45),
        _ex('Abdominal na Polia', 3, '15', 45),
      ]),
      _dia('Treino C — Full-body', [
        'Quadríceps',
        'Peito',
        'Costas',
        'Ombros',
        'Posterior de Coxa',
        'Bíceps',
        'Tríceps',
        'Abdômen'
      ], [
        _ex('Hack Squat', 3, '10', 90),
        _ex('Crucifixo Inclinado com Halteres', 3, '12'),
        _ex('Remada Cavalinho', 4, '10'),
        _ex('Desenvolvimento com Halteres', 3, '10'),
        _ex('Cadeira Flexora', 3, '12'),
        _ex('Rosca Martelo', 3, '12', 45),
        _ex('Supino Fechado', 3, '10'),
        _ex('Elevação de Pernas na Barra', 3, '10'),
      ]),
    ],
  ),
  ProgramaPronto(
    id: 'hipertrofia-abc',
    nome: 'Hipertrofia ABC',
    descricao:
        'Divisão clássica em 3 dias: peito e tríceps, costas e bíceps, pernas e ombros. Um grupo por dia, com volume suficiente para hipertrofia.',
    objetivo: 'Hipertrofia',
    nivel: 'Intermediário',
    tipo: 'Musculação',
    duracaoMin: 60,
    equipamentos: _academia,
    dias: [
      _dia('Treino A — Peito e Tríceps', ['Peito', 'Tríceps'], [
        _ex('Supino Reto com Barra', 4, '8-10', 90),
        _ex('Supino Inclinado com Halteres', 3, '10-12'),
        _ex('Crucifixo Reto com Halteres', 3, '12'),
        _ex('Crossover na Polia', 3, '12'),
        _ex('Tríceps Pulley com Barra', 3, '12', 45),
        _ex('Tríceps Testa', 3, '10'),
        _ex('Supino Fechado', 3, '10'),
      ]),
      _dia('Treino B — Costas e Bíceps', ['Costas', 'Bíceps'], [
        _ex('Puxada Frontal (Pulldown)', 4, '10'),
        _ex('Remada Curvada com Barra', 4, '8-10', 90),
        _ex('Remada Unilateral com Halter', 3, '10'),
        _ex('Pulldown com Braços Estendidos', 3, '12'),
        _ex('Rosca Direta com Barra', 3, '10'),
        _ex('Rosca Alternada com Halteres', 3, '12', 45),
        _ex('Rosca Martelo', 3, '12', 45),
      ]),
      _dia('Treino C — Pernas e Ombros', [
        'Quadríceps',
        'Posterior de Coxa',
        'Ombros',
        'Panturrilha'
      ], [
        _ex('Agachamento Livre', 4, '8-10', 90),
        _ex('Leg Press 45°', 3, '12', 90),
        _ex('Cadeira Extensora', 3, '12'),
        _ex('Mesa Flexora', 3, '12'),
        _ex('Desenvolvimento com Halteres', 3, '10'),
        _ex('Elevação Lateral', 3, '12', 45),
        _ex('Elevação Frontal', 3, '12', 45),
        _ex('Panturrilha em Pé', 4, '15', 45),
      ]),
    ],
  ),
  ProgramaPronto(
    id: 'hipertrofia-abcd',
    nome: 'Hipertrofia ABCD',
    descricao:
        'Quatro dias com um dia só para braços e abdômen. Boa opção para quem quer dar mais atenção aos braços sem tirar volume do resto.',
    objetivo: 'Hipertrofia',
    nivel: 'Intermediário',
    tipo: 'Musculação',
    duracaoMin: 60,
    equipamentos: _academia,
    dias: [
      _dia('Treino A — Peito e Ombros', ['Peito', 'Ombros', 'Tríceps'], [
        _ex('Supino Reto com Barra', 4, '8-10', 90),
        _ex('Supino Inclinado com Halteres', 3, '10'),
        _ex('Peck Deck (Voador)', 3, '12'),
        _ex('Desenvolvimento com Halteres', 3, '10'),
        _ex('Elevação Lateral', 4, '12', 45),
        _ex('Tríceps Corda', 3, '12', 45),
      ]),
      _dia('Treino B — Costas', ['Costas', 'Bíceps'], [
        _ex('Puxada Frontal (Pulldown)', 4, '10'),
        _ex('Remada Sentada na Polia', 4, '10'),
        _ex('Remada Cavalinho', 3, '10'),
        _ex('Pulldown com Braços Estendidos', 3, '12'),
        _ex('Rosca Direta com Barra W', 3, '10', 45),
        _ex('Rosca Concentrada', 3, '12', 45),
      ]),
      _dia('Treino C — Pernas', [
        'Quadríceps',
        'Posterior de Coxa',
        'Glúteos',
        'Panturrilha'
      ], [
        _ex('Agachamento Livre', 4, '8', 120),
        _ex('Leg Press 45°', 4, '10', 90),
        _ex('Cadeira Extensora', 3, '12'),
        _ex('Mesa Flexora', 3, '12'),
        _ex('Elevação Pélvica com Barra', 3, '12'),
        _ex('Panturrilha Sentado', 4, '15', 45),
      ]),
      _dia('Treino D — Braços e Abdômen', ['Bíceps', 'Tríceps', 'Abdômen'], [
        _ex('Rosca Alternada com Halteres', 3, '12', 45),
        _ex('Rosca Scott', 3, '10'),
        _ex('Tríceps Pulley com Barra', 3, '12', 45),
        _ex('Tríceps Francês com Halter', 3, '12', 45),
        _ex('Abdominal Crunch', 3, '15', 45),
        _ex('Prancha', 3, '45 s', 45),
        _ex('Elevação de Pernas Deitado', 3, '12', 45),
      ]),
    ],
  ),
  ProgramaPronto(
    id: 'hipertrofia-abcde',
    nome: 'Hipertrofia ABCDE',
    descricao:
        'Cinco dias, um grupo por dia, com mais volume e cargas mais pesadas. Para quem já treina há bastante tempo e tem 5 dias na semana.',
    objetivo: 'Hipertrofia',
    nivel: 'Avançado',
    tipo: 'Musculação',
    duracaoMin: 60,
    equipamentos: _academia,
    dias: [
      _dia('Treino A — Peito', ['Peito'], [
        _ex('Supino Reto com Barra', 4, '6-8', 120),
        _ex('Supino Inclinado com Barra', 4, '8', 90),
        _ex('Crucifixo Inclinado com Halteres', 3, '12'),
        _ex('Crossover na Polia', 3, '12'),
        _ex('Peck Deck (Voador)', 3, '12'),
        _ex('Pullover com Halter', 3, '12'),
      ]),
      _dia('Treino B — Costas', ['Costas'], [
        _ex('Levantamento Terra', 4, '6', 120),
        _ex('Puxada Frontal (Pulldown)', 4, '8-10', 90),
        _ex('Remada Curvada com Barra', 4, '8', 90),
        _ex('Remada Unilateral com Halter', 3, '10'),
        _ex('Remada Sentada na Polia', 3, '12'),
        _ex('Hiperextensão Lombar', 3, '12'),
      ]),
      _dia('Treino C — Pernas', [
        'Quadríceps',
        'Posterior de Coxa',
        'Glúteos',
        'Panturrilha'
      ], [
        _ex('Agachamento Livre', 4, '6-8', 120),
        _ex('Hack Squat', 3, '10', 90),
        _ex('Leg Press 45°', 3, '12', 90),
        _ex('Cadeira Extensora', 3, '12'),
        _ex('Stiff com Barra', 3, '10', 90),
        _ex('Mesa Flexora', 3, '12'),
        _ex('Panturrilha no Leg Press', 4, '15', 45),
      ]),
      _dia('Treino D — Ombros', ['Ombros'], [
        _ex('Desenvolvimento com Barra', 4, '8', 90),
        _ex('Desenvolvimento Arnold', 3, '10'),
        _ex('Elevação Lateral', 4, '12', 45),
        _ex('Crucifixo Inverso na Máquina', 3, '12'),
        _ex('Face Pull', 3, '15', 45),
        _ex('Encolhimento com Barra', 3, '12'),
      ]),
      _dia('Treino E — Braços', ['Bíceps', 'Tríceps'], [
        _ex('Rosca Direta com Barra', 4, '8'),
        _ex('Rosca Inclinada com Halteres', 3, '10'),
        _ex('Rosca Martelo', 3, '12', 45),
        _ex('Tríceps Testa', 4, '8'),
        _ex('Tríceps Corda', 3, '12', 45),
        _ex('Supino Fechado', 3, '8'),
        _ex('Rosca na Polia', 3, '12', 45),
      ]),
    ],
  ),
  ProgramaPronto(
    id: 'push-pull-legs',
    nome: 'Push / Pull / Legs',
    descricao:
        'Empurrar, puxar e pernas, 3x por semana. Simples de seguir e fácil de progredir carga: cada dia trabalha movimentos parecidos.',
    objetivo: 'Hipertrofia',
    nivel: 'Intermediário',
    tipo: 'Musculação',
    duracaoMin: 60,
    equipamentos: _academia,
    dias: [
      _dia('Treino A — Push (empurrar)', ['Peito', 'Ombros', 'Tríceps'], [
        _ex('Supino Reto com Barra', 4, '8-10', 90),
        _ex('Supino Inclinado com Halteres', 3, '10'),
        _ex('Desenvolvimento com Halteres', 3, '10'),
        _ex('Elevação Lateral', 3, '12', 45),
        _ex('Tríceps Pulley com Barra', 3, '12', 45),
        _ex('Tríceps Testa', 3, '10'),
      ]),
      _dia('Treino B — Pull (puxar)', ['Costas', 'Bíceps'], [
        _ex('Puxada Frontal (Pulldown)', 4, '10'),
        _ex('Remada Curvada com Barra', 4, '8', 90),
        _ex('Remada Sentada na Polia', 3, '12'),
        _ex('Face Pull', 3, '15', 45),
        _ex('Rosca Direta com Barra', 3, '10'),
        _ex('Rosca Martelo', 3, '12', 45),
      ]),
      _dia('Treino C — Legs (pernas)', [
        'Quadríceps',
        'Posterior de Coxa',
        'Glúteos',
        'Panturrilha'
      ], [
        _ex('Agachamento Livre', 4, '8', 120),
        _ex('Leg Press 45°', 3, '12', 90),
        _ex('Cadeira Extensora', 3, '12'),
        _ex('Mesa Flexora', 3, '12'),
        _ex('Elevação Pélvica com Barra', 3, '12'),
        _ex('Panturrilha em Pé', 4, '15', 45),
      ]),
    ],
  ),
  ProgramaPronto(
    id: 'upper-lower',
    nome: 'Upper / Lower',
    descricao:
        'Superior e inferior alternados, 4x por semana. Cada grupo é treinado duas vezes na semana, ótimo para quem quer frequência maior.',
    objetivo: 'Hipertrofia',
    nivel: 'Intermediário',
    tipo: 'Musculação',
    duracaoMin: 55,
    equipamentos: _academia,
    dias: [
      _dia('Treino A — Upper (superior)', [
        'Peito',
        'Costas',
        'Ombros',
        'Bíceps',
        'Tríceps'
      ], [
        _ex('Supino Reto com Barra', 4, '8', 90),
        _ex('Remada Curvada com Barra', 4, '8', 90),
        _ex('Desenvolvimento com Halteres', 3, '10'),
        _ex('Puxada Frontal (Pulldown)', 3, '10'),
        _ex('Rosca Alternada com Halteres', 3, '12', 45),
        _ex('Tríceps Corda', 3, '12', 45),
      ]),
      _dia('Treino B — Lower (inferior)', [
        'Quadríceps',
        'Posterior de Coxa',
        'Glúteos',
        'Panturrilha'
      ], [
        _ex('Agachamento Livre', 4, '8', 120),
        _ex('Leg Press 45°', 3, '12', 90),
        _ex('Stiff com Barra', 3, '10', 90),
        _ex('Cadeira Extensora', 3, '12'),
        _ex('Panturrilha Sentado', 4, '15', 45),
      ]),
      _dia('Treino C — Upper (superior)', [
        'Peito',
        'Costas',
        'Ombros',
        'Bíceps',
        'Tríceps'
      ], [
        _ex('Supino Inclinado com Halteres', 4, '10'),
        _ex('Remada Unilateral com Halter', 3, '10'),
        _ex('Elevação Lateral', 3, '12', 45),
        _ex('Crossover na Polia', 3, '12'),
        _ex('Rosca Martelo', 3, '12', 45),
        _ex('Tríceps Pulley com Barra', 3, '12', 45),
      ]),
      _dia('Treino D — Lower (inferior)', [
        'Quadríceps',
        'Posterior de Coxa',
        'Glúteos',
        'Panturrilha',
        'Abdômen'
      ], [
        _ex('Hack Squat', 3, '10', 90),
        _ex('Mesa Flexora', 3, '12'),
        _ex('Elevação Pélvica com Barra', 3, '12'),
        _ex('Cadeira Flexora', 3, '12'),
        _ex('Panturrilha no Leg Press', 4, '15', 45),
        _ex('Abdominal Crunch', 3, '15', 45),
      ]),
    ],
  ),
  ProgramaPronto(
    id: 'forca-5x5',
    nome: 'Força 5×5',
    descricao:
        'Cinco séries de cinco repetições nos exercícios base, com bastante descanso. Foco em ficar forte nos movimentos compostos; some carga quando completar as 5 séries.',
    objetivo: 'Força',
    nivel: 'Intermediário',
    tipo: 'Musculação',
    duracaoMin: 60,
    equipamentos: ['Barra', 'Banco', 'Barra fixa', 'Paralelas'],
    dias: [
      _dia('Treino A — 5×5', [
        'Quadríceps',
        'Peito',
        'Costas',
        'Tríceps',
        'Abdômen'
      ], [
        _ex('Agachamento Livre', 5, '5', 180),
        _ex('Supino Reto com Barra', 5, '5', 180),
        _ex('Remada Curvada com Barra', 5, '5', 180),
        _ex('Paralelas (Mergulho)', 3, '8', 90),
        _ex('Prancha', 3, '60 s', 60),
      ]),
      _dia('Treino B — 5×5', [
        'Quadríceps',
        'Ombros',
        'Costas',
        'Abdômen'
      ], [
        _ex('Agachamento Livre', 5, '5', 180),
        _ex('Desenvolvimento com Barra', 5, '5', 180),
        _ex('Levantamento Terra', 3, '5', 180),
        _ex('Barra Fixa', 3, '8', 90),
        _ex('Abdominal Crunch', 3, '15', 45),
      ]),
      _dia('Treino C — 5×5', [
        'Quadríceps',
        'Peito',
        'Costas',
        'Tríceps',
        'Abdômen'
      ], [
        _ex('Agachamento Frontal', 5, '5', 180),
        _ex('Supino Inclinado com Barra', 5, '5', 180),
        _ex('Remada Cavalinho', 5, '5', 180),
        _ex('Mergulho no Banco', 3, '10', 60),
        _ex('Elevação de Pernas Deitado', 3, '12', 45),
      ]),
    ],
  ),
  ProgramaPronto(
    id: 'calistenia-iniciante',
    nome: 'Calistenia iniciante',
    descricao:
        'Só o peso do corpo (e uma cadeira para o mergulho). Ideal para começar em casa ou no parque, sem nenhum equipamento.',
    objetivo: 'Resistência',
    nivel: 'Iniciante',
    tipo: 'Calistenia',
    duracaoMin: 40,
    equipamentos: [],
    dias: [
      _dia('Treino A — Corpo inteiro', [
        'Peito',
        'Quadríceps',
        'Costas',
        'Abdômen'
      ], [
        _ex('Flexão Inclinada (mãos elevadas)', 3, '10'),
        _ex('Agachamento Livre (peso do corpo)', 3, '15'),
        _ex('Superman', 3, '12', 45),
        _ex('Prancha', 3, '30 s', 45),
        _ex('Mountain Climber', 3, '20', 45),
      ]),
      _dia('Treino B — Corpo inteiro', [
        'Peito',
        'Quadríceps',
        'Tríceps',
        'Abdômen'
      ], [
        _ex('Flexão de Braço', 3, '8'),
        _ex('Afundo Caminhando (peso do corpo)', 3, '10'),
        _ex('Mergulho no Banco', 3, '10'),
        _ex('Abdominal Crunch', 3, '15', 45),
        _ex('Polichinelo', 3, '20', 45),
      ]),
      _dia('Treino C — Corpo inteiro', [
        'Peito',
        'Quadríceps',
        'Abdômen',
        'Tríceps'
      ], [
        _ex('Flexão Declinada (pés elevados)', 3, '8'),
        _ex('Agachamento com Salto', 3, '10'),
        _ex('Elevação de Pernas Deitado', 3, '12', 45),
        _ex('Burpee', 3, '8'),
        _ex('Flexão Diamante', 3, '6'),
      ]),
    ],
  ),
  ProgramaPronto(
    id: 'corrida-5k',
    nome: 'Corrida 5K',
    descricao:
        'Do zero aos 5 km em treinos de caminhada e corrida leve, 3x por semana. Cada dia é uma sessão com aquecimento, parte principal e desaquecimento.',
    objetivo: 'Resistência',
    nivel: 'Iniciante',
    tipo: 'Corrida',
    duracaoMin: 40,
    equipamentos: ['Esteira/Bicicleta'],
    dias: [
      _dia('Treino A — Intervalado leve', ['Cardio'], [
        _ex('Caminhada na Esteira', 1, '5 min', 0),
        _ex('Corrida Leve', 6, '2 min', 60),
        _ex('Caminhada na Esteira', 1, '5 min', 0),
      ]),
      _dia('Treino B — Contínuo', ['Cardio'], [
        _ex('Caminhada na Esteira', 1, '5 min', 0),
        _ex('Corrida Leve', 1, '20 min', 0),
        _ex('Caminhada na Esteira', 1, '5 min', 0),
      ]),
      _dia('Treino C — Longo progressivo', ['Cardio'], [
        _ex('Caminhada na Esteira', 1, '5 min', 0),
        _ex('Corrida Leve', 3, '8 min', 120),
        _ex('Tiros (Corrida Intervalada)', 4, '400 m', 90),
        _ex('Caminhada na Esteira', 1, '5 min', 0),
      ]),
    ],
  ),
];

/// Se o aluno marcou equipamentos no perfil, diz se este programa dá para
/// fazer com o que ele tem. A marcação é OPCIONAL: sem nada marcado, tudo
/// passa (comportamento igual ao de antes). "Nenhum — só peso do corpo"
/// sozinho só deixa passar programas sem equipamento.
bool programaCompativel(ProgramaPronto p) {
  final meus = appState.equipamentos;
  if (meus.isEmpty) return true;
  if (meus.length == 1 && meus.first == 'Nenhum — só peso do corpo') {
    return p.equipamentos.isEmpty;
  }
  final marcados =
      meus.where((e) => e != 'Nenhum — só peso do corpo').toList();
  return p.equipamentos.every(marcados.contains);
}

/// Pontuação de compatibilidade de um programa pronto com o aluno (item 8:
/// catálogo inteligente — zero tokens, na hora).
class PontuacaoPrograma {
  final ProgramaPronto programa;
  final int pontos;
  final List<String> motivos;
  PontuacaoPrograma(this.programa, this.pontos, this.motivos);
}

/// Ordena o catálogo pela compatibilidade com o perfil do aluno (objetivo,
/// nível, dias por semana, duração e equipamento marcado). Programas
/// incompatíveis com o equipamento marcado ficam de fora. O objetivo
/// "Condicionamento" do perfil equivale a "Resistência" no catálogo.
List<PontuacaoPrograma> programasRecomendados() {
  final perfil = appState.perfil;
  final objetivoAluno =
      perfil.objetivo == 'Condicionamento' ? 'Resistência' : perfil.objetivo;
  final dias = appState.diasDesejados;
  final minutos = appState.minutosDesejados;
  final lista = <PontuacaoPrograma>[];
  for (final p in kCatalogoTreinos) {
    if (!programaCompativel(p)) continue;
    var pontos = 0;
    final motivos = <String>[];
    if (objetivoAluno.isNotEmpty && p.objetivo == objetivoAluno) {
      pontos += 40;
      motivos.add('Seu objetivo: ${p.objetivo}');
    }
    if (perfil.nivel.isNotEmpty && p.nivel == perfil.nivel) {
      pontos += 25;
      motivos.add('Seu nível: ${p.nivel}');
    }
    final difDias = (p.diasPorSemana - dias).abs();
    if (difDias == 0) {
      pontos += 20;
      motivos.add('${p.diasPorSemana} dias/semana, como você quer');
    } else if (difDias == 1) {
      pontos += 10;
    }
    final difMin = (p.duracaoMin - minutos).abs();
    if (difMin <= 10) {
      pontos += 15;
      motivos.add('~${p.duracaoMin} min por treino');
    } else if (difMin <= 20) {
      pontos += 8;
    }
    if (appState.equipamentos.isNotEmpty) {
      pontos += 10;
      motivos.add('Dá para fazer com seu equipamento');
    }
    lista.add(PontuacaoPrograma(p, pontos, motivos));
  }
  lista.sort((a, b) => b.pontos.compareTo(a.pontos));
  return lista;
}
