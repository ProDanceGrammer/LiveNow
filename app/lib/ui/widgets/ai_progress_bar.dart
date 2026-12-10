import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/database.dart';
import '../../domain/ai/ai_protocol.dart';
import '../../domain/ai/job_progress.dart' show ProgressSnapshot;
import '../ai_providers.dart';
import 'ai_message_widgets.dart' show aiContent;

/// The line pinned above the chat's input: the job the hub is working on (its
/// step, a bar, "about 1:20 left"), ticking every second between the hub's
/// writes. Between the user's answer and the hub picking it up it says
/// "Sending your answer…". Hidden when nothing is running, when a job waits for
/// the user (the question / draft card is the prompt) and when it is done or
/// failed.
class AiProgressBar extends ConsumerStatefulWidget {
  const AiProgressBar({super.key, required this.threadId});

  final String threadId;

  @override
  ConsumerState<AiProgressBar> createState() => _AiProgressBarState();
}

class _AiProgressBarState extends ConsumerState<AiProgressBar> {
  Timer? _tick;

  /// The step row this line last saw and the time its elapsed time counts
  /// from: the hub's `started`, unless that is ahead of this device's clock
  /// (then the moment this device first saw the row, never a negative time).
  String? _seenKey;
  DateTime? _since;

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  void _ticking(bool on) {
    if (on && _tick == null) {
      _tick = Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted) setState(() {});
      });
    } else if (!on && _tick != null) {
      _tick!.cancel();
      _tick = null;
    }
  }

  static String _clock(Duration d) {
    final s = d.inSeconds < 0 ? 0 : d.inSeconds;
    return '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}';
  }

  /// The job to show: the newest one being worked on, else one whose answer
  /// the hub has not picked up yet (null: nothing to show).
  ({AiJob job, bool sending})? _pick(List<AiJob> jobs, AiMessage? answer) {
    AiJob? newest;
    for (final j in jobs) {
      if (AiJobState.active.contains(j.state) &&
          (newest == null || j.createdAt.compareTo(newest.createdAt) > 0)) {
        newest = j;
      }
    }
    if (newest != null) return (job: newest, sending: false);
    if (answer != null) {
      for (final j in jobs) {
        if (j.id == answer.jobId &&
            AiJobState.waiting.contains(j.state) &&
            answer.createdAt.compareTo(j.updatedAt) > 0) {
          return (job: j, sending: true);
        }
      }
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final jobs = ref.watch(aiLiveJobsProvider(widget.threadId)).asData?.value ?? const <AiJob>[];
    final answer = ref.watch(aiLastAnswerProvider(widget.threadId)).asData?.value;
    final picked = _pick(jobs, answer);
    if (picked == null) {
      _ticking(false);
      return const SizedBox.shrink();
    }
    final job = picked.job;
    final statusRow = picked.sending ? null : ref.watch(aiJobStatusProvider(job.id)).asData?.value;
    final snap = statusRow == null ? null : ProgressSnapshot.fromJson(aiContent(statusRow));
    final now = DateTime.now();
    String label;
    double? pct;
    Duration? left;
    if (picked.sending) {
      label = 'Sending your answer…';
    } else if (snap == null) {
      label = job.state == AiJobState.queued ? 'Waiting for the hub…' : 'Working…';
    } else {
      final key = '${job.id}|${snap.key}|${snap.started.toIso8601String()}';
      if (key != _seenKey) {
        _seenKey = key;
        _since = snap.started.isAfter(now) ? now : snap.started;
      }
      pct = snap.percentAt(now, since: _since);
      left = snap.remainingAt(now, since: _since);
      final n = snap.stepIndex;
      final of = snap.stepCount;
      label = [
        snap.label,
        if (snap.detail != null && snap.detail!.isNotEmpty) snap.detail!,
        if (n != null && of != null && of > 1) '$n/$of',
      ].join(' · ');
    }
    // Only a step the hub reported moves; a line without one ("Waiting for the
    // hub…", "Sending your answer…") has no bar and nothing to tick.
    _ticking(pct != null);
    final style = Theme.of(context).textTheme.bodySmall;
    // "37% · about 1:20 left": the share done and the time still expected.
    final leftText = [
      if (pct != null) '${pct.floor()}%',
      if (left != null) left.inSeconds <= 0 ? 'almost done' : 'about ${_clock(left)} left',
    ].join(' · ');
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 900),
        child: Padding(
          key: const ValueKey('ai-progress-bar'),
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 2),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      label,
                      key: const ValueKey('ai-progress-label'),
                      style: style,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (leftText.isNotEmpty) ...[
                    const SizedBox(width: 8),
                    Text(leftText, key: const ValueKey('ai-progress-left'), style: style),
                  ],
                ],
              ),
              // A reported step moves the bar; while the user's answer is on
              // its way to the hub the bar runs without a value (the tap was seen).
              if (pct != null || picked.sending) ...[
                const SizedBox(height: 4),
                ClipRRect(
                  borderRadius: BorderRadius.circular(2),
                  child: LinearProgressIndicator(
                    key: const ValueKey('ai-progress-indicator'),
                    value: pct == null ? null : (pct / 100).clamp(0.0, 1.0),
                    minHeight: 3,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
