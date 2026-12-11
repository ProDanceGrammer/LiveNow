/// The vocabulary the chat (phone / desktop), the hub's worker and the sync
/// share: message roles and kinds, the job state machine, and the JSON shapes
/// of the cards stored in `ai_messages.content_json` / `ai_jobs.payload_json`.
/// Plain strings (not enums) in the database so an older app tolerates a newer
/// value; the constants here are the only place they are spelled.
library;

import 'dart:convert';

/// `ai_messages.role`
abstract final class AiRole {
  static const user = 'user';
  static const assistant = 'assistant';
  static const system = 'system';
}

/// `ai_messages.kind`
abstract final class AiMessageKind {
  /// Plain text (a user line, an assistant sentence).
  static const text = 'text';

  /// A user message carrying a photo (the image is in `ai_blobs`).
  static const photo = 'photo';

  /// The live status line of a job (the worker updates ONE row in place).
  static const status = 'status';

  /// The assistant's draft: lines, categories, sums. Nothing is written yet.
  static const draft = 'draft';

  /// Numbered questions with options (see [QuestionCard]).
  static const question = 'question';

  /// What was recorded after a commit (lines + the batch id for Undo).
  static const result = 'result';

  /// The user's decision on a draft: confirm / reject (+ line edits).
  static const confirm = 'confirm';

  /// Something went wrong (the text says what to do).
  static const error = 'error';

  /// The user asks the hub to run a failed job again (a user row linked to the
  /// job; the hub requeues the job and marks the row `{"handled": true}`).
  static const retry = 'retry';
}

/// `ai_jobs.state`
abstract final class AiJobState {
  static const queued = 'queued';
  static const running = 'running';

  /// Waiting for the user to answer a question card.
  static const needsInput = 'needs_input';

  /// A draft is shown; waiting for Confirm / Reject.
  static const draftReady = 'draft_ready';
  static const committing = 'committing';
  static const done = 'done';
  static const failed = 'failed';

  /// States in which the worker still has something to do.
  static const active = {queued, running, committing};

  /// States that wait for the user.
  static const waiting = {needsInput, draftReady};

  static bool isFinal(String s) => s == done || s == failed;
}

/// `ai_jobs.kind`
abstract final class AiJobKind {
  /// A photo of a shop receipt.
  static const receipt = 'receipt';

  /// A photo of a bank screenshot (amount + rate).
  static const screenshot = 'screenshot';

  /// One message with several photos of unknown type: the hub tells receipt
  /// from bank screenshot by the text on each (the app has no switch).
  static const photos = 'photos';

  /// A bazaar checklist pasted as text.
  static const bazaar = 'bazaar';

  /// A free-text request ('moved 12,582.50 from FOP to Monobank').
  static const text = 'text';

  /// A bank statement file (CSV / XLSX / XLS) with an optional caption: ONE
  /// blob of kind `statement` (its `mime` set), message content
  /// `{v: 3, blob_ids: [id], kind: 'statement', file_name, size}`. The hub
  /// answers with one summary draft (`{type: 'statement', ...}`).
  static const statement = 'statement';

  /// Two bank screenshots of one message that are ONE conversion between the
  /// user's own accounts (money out of one, the same value into another): a
  /// child job of a `photos` job, made by the hub. Payload `conversion` =
  /// the proposal (amounts, currencies, day), `blob_ids` = [out, in]. Asks
  /// which accounts (when a currency has several) and for a Confirm; then
  /// writes the transfer, or treats both as separate screenshots.
  static const conversion = 'conversion';

  /// Jobs that make a draft / record a batch of transactions. A text job counts
  /// too: a purchase told in words makes a draft (transfers finish at once).
  static bool recordsBatch(String kind) =>
      kind == receipt ||
      kind == bazaar ||
      kind == photos ||
      kind == text ||
      kind == screenshot ||
      kind == statement ||
      kind == conversion;
}

/// Stage strings the worker writes to `ai_jobs.stage` and the status message.
abstract final class AiStage {
  static const queued = 'Queued';
  static const reading = 'Reading receipt';
  static const matching = 'Matching categories';
  static const checking = 'Checking sums';
  static const waiting = 'Waiting for you';
  static const saving = 'Saving';
  static const done = 'Done';
}

/// `ai_messages.content_json` of a [AiMessageKind.question] message.
class QuestionCard {
  const QuestionCard(this.questions);

  final List<Question> questions;

  Map<String, dynamic> toJson() => {
    'v': 1,
    'questions': [for (final q in questions) q.toJson()],
  };

  factory QuestionCard.fromJson(Map<String, dynamic> j) => QuestionCard([
    if (j['questions'] is List)
      for (final q in j['questions'] as List)
        if (q is Map) Question.fromJson(Map<String, dynamic>.from(q)),
  ]);
}

class Question {
  const Question({
    required this.id,
    required this.text,
    this.options = const [],
    this.optionIds = const [],
    this.recommended,
    this.answer,
    this.answerId,
  });

  /// Stable within the job (e.g. `weight:3`), so an answer maps back to a line.
  final String id;
  final String text;
  final List<String> options;

  /// What each option stands for, parallel to [options] (a category id, or
  /// `create:<group id>`; empty string = nothing but its text). Two options can
  /// read alike, so a tapped option is answered by this id, never by its name.
  /// Empty for questions whose options are plain words.
  final List<String> optionIds;

  /// Index into [options] the assistant recommends (a quick-reply chip).
  final int? recommended;

  /// Set when the user answered (the worker reads it).
  final String? answer;

  /// The [optionIds] entry of the tapped option; null for a typed answer.
  final String? answerId;

  Map<String, dynamic> toJson() => {
    'id': id,
    'text': text,
    'options': options,
    if (optionIds.isNotEmpty) 'option_ids': optionIds,
    'recommended': recommended,
    'answer': answer,
    if (answerId != null) 'answer_id': answerId,
  };

  factory Question.fromJson(Map<String, dynamic> j) => Question(
    id: (j['id'] ?? '').toString(),
    text: (j['text'] ?? '').toString(),
    options: [
      if (j['options'] is List)
        for (final o in j['options'] as List) o.toString(),
    ],
    optionIds: [
      if (j['option_ids'] is List)
        for (final o in j['option_ids'] as List) o?.toString() ?? '',
    ],
    recommended: j['recommended'] is int ? j['recommended'] as int : null,
    answer: j['answer']?.toString(),
    answerId: j['answer_id']?.toString(),
  );
}

/// `ai_messages.content_json` of a [AiMessageKind.confirm] message: the user's
/// decision on a draft. `action` is `confirm` or `reject`; `edits` are line
/// changes made in the tap-to-edit sheet before confirming.
class ConfirmDecision {
  const ConfirmDecision({
    required this.draftMessageId,
    required this.confirm,
    this.edits = const [],
    this.added = const [],
    this.acceptMismatch = false,
  });

  final String draftMessageId;
  final bool confirm;
  final List<LineEdit> edits;

  /// The user saw that the lines do not add up to the receipt's total (or the
  /// total was not read) and chose to save the draft as it is.
  final bool acceptMismatch;

  /// Lines the user added by hand (missed by the OCR).
  final List<AddedLine> added;

  Map<String, dynamic> toJson() => {
    'v': 1,
    'draft_message_id': draftMessageId,
    'action': confirm ? 'confirm' : 'reject',
    'edits': [for (final e in edits) e.toJson()],
    if (added.isNotEmpty) 'added': [for (final a in added) a.toJson()],
    if (acceptMismatch) 'accept_mismatch': true,
  };

  factory ConfirmDecision.fromJson(Map<String, dynamic> j) => ConfirmDecision(
    draftMessageId: (j['draft_message_id'] ?? '').toString(),
    confirm: j['action'] != 'reject',
    edits: [
      if (j['edits'] is List)
        for (final e in j['edits'] as List)
          if (e is Map) LineEdit.fromJson(Map<String, dynamic>.from(e)),
    ],
    added: AddedLine.listFromJson(j['added']),
    acceptMismatch: j['accept_mismatch'] == true,
  );
}

/// Where a NEW category goes, as the user chose it: under the existing
/// category [anchorId] (null = the top level), inside the NEW parents
/// [newParents] created there first, top-down (the new category goes under the
/// last one). `{}` in JSON = the top level, no new parents.
class NewCategoryPlace {
  const NewCategoryPlace({this.anchorId, this.newParents = const []});

  /// Deepest chain of new parents taken (a guard against silly input).
  static const maxNewParents = 5;
  static const maxNameLength = 200;

  final String? anchorId;
  final List<String> newParents;

  bool get isTopLevel => anchorId == null && newParents.isEmpty;

  /// This place with [name] as one more new parent at its end.
  NewCategoryPlace withNewParent(String name) =>
      NewCategoryPlace(anchorId: anchorId, newParents: [...newParents, name]);

  Map<String, dynamic> toJson() => {
    if (anchorId != null) 'parent_id': anchorId,
    if (newParents.isNotEmpty) 'new_parents': newParents,
  };

  /// Tolerant: null for anything that is not a map; bad names are dropped.
  static NewCategoryPlace? fromJson(Object? j) {
    if (j is! Map) return null;
    final a = j['parent_id']?.toString();
    final names = <String>[
      if (j['new_parents'] is List)
        for (final n in j['new_parents'] as List)
          if (n is String && n.trim().isNotEmpty && n.trim().length <= maxNameLength) n.trim(),
    ];
    return NewCategoryPlace(
      anchorId: a == null || a.isEmpty ? null : a,
      newParents: names.take(maxNewParents).toList(),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is NewCategoryPlace &&
      other.anchorId == anchorId &&
      other.newParents.join('\u0000') == newParents.join('\u0000');

  @override
  int get hashCode => Object.hash(anchorId, newParents.join('\u0000'));
}

/// The answer id of "create «[name]» at [place]" on a category question.
String placeAnswerId(String name, NewCategoryPlace place) =>
    'place:${jsonEncode({'name': name, ...place.toJson()})}';

/// [placeAnswerId] read back: the new category's name and its place.
({String name, NewCategoryPlace place})? parsePlaceAnswerId(String? id) {
  if (id == null || !id.startsWith('place:')) return null;
  try {
    final j = jsonDecode(id.substring(6));
    if (j is! Map) return null;
    final name = (j['name'] ?? '').toString().trim();
    if (name.isEmpty || name.length > NewCategoryPlace.maxNameLength) return null;
    return (name: name, place: NewCategoryPlace.fromJson(j)!);
  } catch (_) {
    return null;
  }
}

/// A receipt line the user added by hand: it counts toward the printed total.
class AddedLine {
  const AddedLine({
    required this.name,
    required this.amount,
    this.categoryId,
    this.newName,
    this.newPlace,
  });

  static const maxEntries = 50;
  static const maxNameLength = 200;

  final String name;
  final double amount;

  /// An existing category; with [newName] it is the GROUP the new category goes in.
  final String? categoryId;
  final String? newName;

  /// Where the new category [newName] goes (wins over [categoryId]).
  final NewCategoryPlace? newPlace;

  Map<String, dynamic> toJson() => {
    'name': name,
    'amount': amount,
    if (categoryId != null) 'category_id': categoryId,
    if (newName != null) 'new_name': newName,
    if (newPlace != null) 'new_place': newPlace!.toJson(),
  };

  /// Tolerant: malformed entries are skipped, at most [maxEntries] are kept.
  static List<AddedLine> listFromJson(Object? raw) {
    final out = <AddedLine>[];
    if (raw is! List) return out;
    for (final e in raw) {
      if (out.length >= maxEntries) break;
      if (e is! Map) continue;
      final name = (e['name'] ?? '').toString().trim();
      final amount = e['amount'];
      if (name.isEmpty || name.length > maxNameLength) continue;
      if (amount is! num || !amount.isFinite || amount <= 0) continue;
      final cat = e['category_id']?.toString();
      final nn = e['new_name']?.toString().trim();
      out.add(
        AddedLine(
          name: name,
          amount: amount.toDouble(),
          categoryId: cat == null || cat.isEmpty ? null : cat,
          newName: nn == null || nn.isEmpty ? null : nn,
          newPlace: NewCategoryPlace.fromJson(e['new_place']),
        ),
      );
    }
    return out;
  }
}

/// A change to one draft line (null = unchanged).
class LineEdit {
  const LineEdit({
    required this.index,
    this.categoryId,
    this.quantity,
    this.unitPrice,
    this.unit,
    this.newName,
    this.newPlace,
    this.misread = false,
  });

  final int index;

  /// The OCR misread this line: drop it WITHOUT lowering the printed total
  /// (unlike the typed "видали рядок N", which also reduces the expected total).
  final bool misread;

  /// An existing category; with [newName] it is the GROUP the new category goes in.
  final String? categoryId;
  final double? quantity;
  final double? unitPrice;

  /// `kilogram` or `piece`.
  final String? unit;

  /// Create a new category of this name under the group [categoryId].
  final String? newName;

  /// Where the new category [newName] goes (wins over [categoryId]; an older
  /// hub ignores it and uses [categoryId]).
  final NewCategoryPlace? newPlace;

  Map<String, dynamic> toJson() => {
    'i': index,
    'category_id': categoryId,
    'quantity': quantity,
    'unit_price': unitPrice,
    if (unit != null) 'unit': unit,
    if (newName != null) 'new_name': newName,
    if (newPlace != null) 'new_place': newPlace!.toJson(),
    if (misread) 'misread': true,
  };

  factory LineEdit.fromJson(Map<String, dynamic> j) => LineEdit(
    misread: j['misread'] == true,
    index: (j['i'] as num?)?.toInt() ?? 0,
    categoryId: j['category_id']?.toString(),
    quantity: (j['quantity'] as num?)?.toDouble(),
    unitPrice: (j['unit_price'] as num?)?.toDouble(),
    unit: j['unit']?.toString(),
    newName: j['new_name']?.toString(),
    newPlace: NewCategoryPlace.fromJson(j['new_place']),
  );
}

/// `ai_jobs.payload_json`: what the worker needs to start.
class JobPayload {
  const JobPayload({
    this.messageId,
    this.blobIds = const [],
    this.text,
    this.screenshots = const [],
    this.receiptCount = 0,
    this.planCategory,
    this.planItem,
    this.planRecipient,
    this.conversion,
  });

  /// A `conversion` job: the proposal (see `ConversionProposal.toJson`) plus
  /// `applied` = how many answers the hub has already read.
  final Map<String, dynamic>? conversion;

  /// What the user's message said about this receipt (read once by the parent
  /// job, see `MessagePlan`): the category every line goes in, what was bought,
  /// and for whom. Stored, so a re-run of the child is deterministic.
  final String? planCategory;
  final String? planItem;
  final String? planRecipient;

  /// Bank-screenshot readings (`rate` / `use` / `count`) found in the same
  /// message as this receipt; the receipt job picks the one that fits its
  /// total. Written by the hub when it splits a multi-receipt message.
  final List<Map<String, dynamic>> screenshots;

  /// How many receipts the original message had (1 = the receipt and its
  /// screenshot were sent together).
  final int receiptCount;

  /// The user message that started the job.
  final String? messageId;

  /// `ai_blobs` ids (the photos), in order.
  final List<String> blobIds;

  /// Pasted text (bazaar note / free text), when the job has no photo.
  final String? text;

  String encode() => jsonEncode({
    'message_id': messageId,
    'blob_ids': blobIds,
    'text': text,
    if (screenshots.isNotEmpty) 'screenshots': screenshots,
    if (receiptCount > 0) 'receipt_count': receiptCount,
    if (planCategory != null) 'plan_category': planCategory,
    if (planItem != null) 'plan_item': planItem,
    if (planRecipient != null) 'plan_recipient': planRecipient,
    if (conversion != null) 'conversion': conversion,
  });

  factory JobPayload.decode(String json) {
    try {
      final j = jsonDecode(json);
      if (j is! Map) return const JobPayload();
      return JobPayload(
        messageId: j['message_id']?.toString(),
        blobIds: [
          if (j['blob_ids'] is List)
            for (final b in j['blob_ids'] as List) b.toString(),
        ],
        text: j['text']?.toString(),
        screenshots: [
          if (j['screenshots'] is List)
            for (final s in j['screenshots'] as List)
              if (s is Map) Map<String, dynamic>.from(s),
        ],
        receiptCount: (j['receipt_count'] as num?)?.toInt() ?? 0,
        planCategory: j['plan_category']?.toString(),
        planItem: j['plan_item']?.toString(),
        planRecipient: j['plan_recipient']?.toString(),
        conversion: j['conversion'] is Map
            ? Map<String, dynamic>.from(j['conversion'] as Map)
            : null,
      );
    } catch (_) {
      return const JobPayload();
    }
  }
}

/// `ai_settings` keys (the hub's device-local settings).
abstract final class AiSettingKey {
  static const llmUrl = 'llm_url';
  static const llmModel = 'llm_model';
  static const llmToken = 'llm_token';
  static const ocrUrl = 'ocr_url';
  static const visionModel = 'vision_model';

  /// How many receipts need a draft first (then auto-commit). Default 5.
  static const draftFirstCount = 'draft_first_count';

  /// How many receipts were already confirmed (drives the switch above).
  static const confirmedCount = 'confirmed_count';
  static const photoRetentionDays = 'photo_retention_days';

  /// How long the job steps take on this hub (JSON of learned factors).
  static const stepTimings = 'step_timings';

  /// How long a whole run takes per job kind and photo count (JSON, learned).
  static const jobTotals = 'job_totals';
}
