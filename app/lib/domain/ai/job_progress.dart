import 'dart:convert';
import 'dart:math' as math;

/// Told before each slow call deep inside the work (a model call): [key] is a
/// step key of [JobSteps], [done] of [total] calls of that kind, [units] the
/// items in this call.
typedef StepReporter =
    Future<void> Function(String key, {int done, int total, int units});

/// Step keys and their texts (English, like the stages).
abstract final class JobSteps {
  static const startOcr = 'start_ocr';
  static const startModel = 'start_model';
  static const ocr = 'ocr';
  static const lines = 'lines';
  static const translate = 'translate';
  static const categories = 'categories';
  static const choice = 'choice';
  static const checks = 'checks';
  static const apply = 'apply';
  static const payment = 'payment';
  static const message = 'message';
  static const statementRead = 'statement_read';
  static const statementRules = 'statement_rules';
  static const saving = 'saving';
  static const model = 'model';

  static String label(String key) => switch (key) {
    startOcr => "Starting the hub's OCR service",
    startModel => "Starting the hub's model server",
    ocr => 'Reading the photo (OCR)',
    lines => 'Reading receipt lines',
    translate => 'Translating names',
    categories => 'Matching categories',
    choice => 'Choosing a category',
    checks => 'Checking sums',
    apply => 'Applying your answer',
    payment => 'Matching the payment',
    message => 'Reading your message',
    statementRead => 'Reading the statement file',
    statementRules => 'Sorting the statement rows',
    saving => 'Saving to the budget',
    model => 'Asking the model',
    _ => key,
  };
}

/// One planned step: [units] scale its time estimate (photos, names, items).
class JobStep {
  const JobStep(this.key, {this.detail, this.units = 1});

  final String key;
  final String? detail;
  final int units;
}

/// How long the steps take on THIS hub: a seed per step (fixed + per unit),
/// times a learned factor (an average of actual / seed, α 0.3). Saved in the
/// hub-local `ai_settings`, so the first jobs guess and later ones fit the PC.
class StepTimings {
  StepTimings([Map<String, double>? factors]) : _factors = {...?factors};

  final Map<String, double> _factors;

  static const _alpha = 0.3;

  /// (fixed ms, ms per unit) before anything was learned.
  static (int, int) seed(String key) => switch (key) {
    JobSteps.startOcr => (20000, 0),
    JobSteps.startModel => (30000, 0),
    JobSteps.ocr => (0, 8000),
    JobSteps.lines => (15000, 0),
    JobSteps.model => (15000, 0),
    JobSteps.translate => (20000, 3000),
    JobSteps.categories => (40000, 6000),
    JobSteps.choice => (25000, 0),
    JobSteps.statementRead => (1500, 5),
    JobSteps.statementRules => (2000, 25),
    _ => (1000, 0),
  };

  static int _seedMs(String key, int units) {
    final (fixed, per) = seed(key);
    return fixed + per * math.max(units, 1);
  }

  int estimateMs(String key, int units) =>
      math.max(200, (_seedMs(key, units) * (_factors[key] ?? 1.0)).round());

  void learn(String key, int units, int actualMs) {
    final ratio = (actualMs / _seedMs(key, units)).clamp(0.02, 50.0);
    final old = _factors[key];
    _factors[key] = old == null ? ratio : old + _alpha * (ratio - old);
  }

  double? factor(String key) => _factors[key];

  String encode() => jsonEncode(_factors);

  factory StepTimings.decode(String? text) {
    if (text == null || text.trim().isEmpty) return StepTimings();
    try {
      final j = jsonDecode(text);
      if (j is! Map) return StepTimings();
      return StepTimings({
        for (final e in j.entries)
          if (e.value is num && (e.value as num) > 0) '${e.key}': (e.value as num).toDouble(),
      });
    } catch (_) {
      return StepTimings();
    }
  }
}

/// How long a whole run takes on THIS hub, per job kind and photo count
/// (`receipt|1`, `photos|3`, `text|0`, `receipt|resume`): an average of the
/// real totals (α 0.3). It gives the first estimate, before the plan is known,
/// and is blended into the later ones. Saved in the hub-local `ai_settings`
/// (`AiSettingKey.jobTotals`), never synced.
class JobTotals {
  JobTotals([Map<String, double>? ms]) : _ms = {...?ms};

  final Map<String, double> _ms;

  static const _alpha = 0.3;

  static String keyFor(String kind, int photos, {bool resume = false}) =>
      resume ? '$kind|resume' : '$kind|$photos';

  int? expectedMs(String key) => _ms[key]?.round();

  void learn(String key, int actualMs) {
    if (actualMs <= 0) return;
    final old = _ms[key];
    _ms[key] = old == null ? actualMs.toDouble() : old + _alpha * (actualMs - old);
  }

  String encode() => jsonEncode(_ms);

  factory JobTotals.decode(String? text) {
    if (text == null || text.trim().isEmpty) return JobTotals();
    try {
      final j = jsonDecode(text);
      if (j is! Map) return JobTotals();
      return JobTotals({
        for (final e in j.entries)
          if (e.value is num && (e.value as num) > 0) '${e.key}': (e.value as num).toDouble(),
      });
    } catch (_) {
      return JobTotals();
    }
  }
}

/// What the status line shows: the step, its share of the bar and when it
/// began, so a phone can move the bar between two writes.
class ProgressSnapshot {
  const ProgressSnapshot({
    required this.key,
    required this.label,
    this.detail,
    required this.pctFrom,
    required this.pctTo,
    required this.started,
    required this.estimateMs,
    this.remainingMs,
    this.stepIndex,
    this.stepCount,
  });

  final String key;
  final String label;
  final String? detail;
  final double pctFrom;
  final double pctTo;
  final DateTime started;
  final int estimateMs;

  /// Expected time from [started] to the end of the run (this step and every
  /// step still planned); null on rows of older hubs.
  final int? remainingMs;

  /// This step's number and how many the run has planned so far (null on rows
  /// of older hubs).
  final int? stepIndex;
  final int? stepCount;

  /// The text for the chat (also what an older app shows).
  String get text =>
      [label, if (detail != null && detail!.isNotEmpty) detail!, '${pctFrom.floor()}%'].join(' · ');

  Map<String, dynamic> toJson() => {
    'step': key,
    'label': label,
    if (detail != null) 'detail': detail,
    'pct_from': double.parse(pctFrom.toStringAsFixed(1)),
    'pct_to': double.parse(pctTo.toStringAsFixed(1)),
    'started': started.toUtc().toIso8601String(),
    'estimate_ms': estimateMs,
    if (remainingMs != null) 'remaining_ms': remainingMs,
    if (stepIndex != null) 'step_index': stepIndex,
    if (stepCount != null) 'step_count': stepCount,
  };

  static ProgressSnapshot? fromJson(Map<String, dynamic> j) {
    final key = j['step'];
    final from = j['pct_from'];
    final to = j['pct_to'];
    final started = DateTime.tryParse('${j['started']}');
    final est = j['estimate_ms'];
    if (key is! String || from is! num || to is! num || started == null || est is! num) {
      return null;
    }
    return ProgressSnapshot(
      key: key,
      label: j['label'] is String ? j['label'] as String : JobSteps.label(key),
      detail: j['detail'] is String ? j['detail'] as String : null,
      pctFrom: from.toDouble(),
      pctTo: to.toDouble(),
      started: started,
      estimateMs: est.toInt(),
      remainingMs: j['remaining_ms'] is num ? (j['remaining_ms'] as num).toInt() : null,
      stepIndex: j['step_index'] is num ? (j['step_index'] as num).toInt() : null,
      stepCount: j['step_count'] is num ? (j['step_count'] as num).toInt() : null,
    );
  }

  /// The bar at [now]: from [pctFrom] towards [pctTo] by the time spent, never
  /// past 95 % of the step (a slow step waits there instead of lying).
  ///
  /// [since] replaces [started] when the writer's clock is ahead of ours (see
  /// the chat's progress line).
  double percentAt(DateTime now, {DateTime? since}) {
    final spent = now.difference(since ?? started).inMilliseconds;
    final f = estimateMs <= 0 ? 0.95 : (spent / estimateMs).clamp(0.0, 0.95);
    return pctFrom + (pctTo - pctFrom) * f;
  }

  /// Time left of the whole run at [now], null when the hub did not say.
  Duration? remainingAt(DateTime now, {DateTime? since}) {
    final r = remainingMs;
    if (r == null) return null;
    final spent = now.difference(since ?? started).inMilliseconds;
    return Duration(milliseconds: math.max(0, r - math.max(0, spent)));
  }
}

/// The steps of one processing run. The remaining share of the bar (100 −
/// what is done) is split among the steps still planned by their estimates,
/// so the bar never goes back when the plan changes.
class JobProgress {
  JobProgress({
    required this.timings,
    required this._clock,
    this.totals,
    this.totalKey,
  });

  final StepTimings timings;

  /// Whole-run averages and this run's key in them (both null: not learned).
  final JobTotals? totals;
  final String? totalKey;
  late final DateTime _runStart = _clock();
  int _begun = 0;

  /// Share of the job-total estimate in the remaining time.
  static const _totalWeight = 0.4;
  final DateTime Function() _clock;

  final List<JobStep> _planned = [];
  JobStep? _current;
  DateTime? _currentStart;
  double _pct = 0;
  double _currentTo = 0;

  /// Replaces what is still to come (after the current step).
  void plan(List<JobStep> steps) {
    _planned
      ..clear()
      ..addAll(steps);
  }

  /// Planned steps of [key] after the current one become [count] of them
  /// (a model reports how many calls a stage really needs).
  void replanCount(String key, int count, {int units = 1}) {
    final at = _planned.indexWhere((s) => s.key == key);
    _planned.removeWhere((s) => s.key == key);
    if (count <= 0) return;
    final insert = at < 0 ? 0 : math.min(at, _planned.length);
    _planned.insertAll(insert, [for (var i = 0; i < count; i++) JobStep(key, units: units)]);
  }

  /// Ends the current step (its time is learned) and starts [step]. Planned
  /// steps before the first of the same key are dropped (they were skipped).
  ProgressSnapshot begin(JobStep step) {
    _finishCurrent();
    final at = _planned.indexWhere((s) => s.key == step.key);
    if (at >= 0) _planned.removeRange(0, at + 1);
    final now = _clock();
    final est = timings.estimateMs(step.key, step.units);
    final rest = est + _planned.fold<int>(0, (a, s) => a + timings.estimateMs(s.key, s.units));
    final runStart = _runStart; // the run's clock starts with its first step
    _begun++;
    var remaining = rest;
    final key = totalKey;
    final expected = key == null ? null : totals?.expectedMs(key);
    if (expected != null) {
      final byTotal = math.max(est, expected - now.difference(runStart).inMilliseconds);
      remaining = (rest * (1 - _totalWeight) + byTotal * _totalWeight).round();
    }
    _current = step;
    _currentStart = now;
    _currentTo = _pct + (100 - _pct) * est / rest;
    return ProgressSnapshot(
      key: step.key,
      label: JobSteps.label(step.key),
      detail: step.detail,
      pctFrom: _pct,
      pctTo: _currentTo,
      started: now,
      estimateMs: est,
      remainingMs: remaining,
      stepIndex: _begun,
      stepCount: _begun + _planned.length,
    );
  }

  /// The run ended normally: the last step's time and the run's total are
  /// learned too.
  void finish() {
    _finishCurrent();
    _planned.clear();
    final key = totalKey;
    if (key != null && _begun > 0) {
      totals?.learn(key, _clock().difference(_runStart).inMilliseconds);
    }
  }

  /// The run ended badly: what was measured so far is not learned.
  void abandon() {
    _current = null;
    _currentStart = null;
    _planned.clear();
  }

  double get percent => _pct;

  void _finishCurrent() {
    final s = _current;
    final t = _currentStart;
    if (s != null && t != null) {
      timings.learn(s.key, s.units, _clock().difference(t).inMilliseconds);
      _pct = _currentTo;
    }
    _current = null;
    _currentStart = null;
  }
}
