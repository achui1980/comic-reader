import 'package:flutter/material.dart';
import 'package:get_it/get_it.dart';
import 'package:comic_reader/core/ai/ai_service.dart';
import 'package:comic_reader/data/local/ai_metadata_store.dart';
import 'package:comic_reader/domain/entities/entities.dart';

/// Self-contained AI metadata block shown on the detail page.
///
/// On mount it reads any cached [AiMetadata] for this work from
/// [AiMetadataStore]. When AI is configured (via the AI settings page) it
/// offers an "AI 整理" button that calls [AiService.normalizeMetadata], caches
/// the result permanently, and renders normalized tags / summary / original
/// title. When AI is not usable and there is no cached result, the whole
/// section is hidden.
class AiMetadataSection extends StatefulWidget {
  const AiMetadataSection({super.key, required this.manga});

  final MangaDetail manga;

  @override
  State<AiMetadataSection> createState() => _AiMetadataSectionState();
}

class _AiMetadataSectionState extends State<AiMetadataSection> {
  final AiMetadataStore _store = GetIt.instance<AiMetadataStore>();
  final AiService _ai = GetIt.instance<AiService>();

  bool _loading = true;
  bool _running = false;
  bool _aiUsable = false;
  AiMetadata? _metadata;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final cached =
        await _store.get(widget.manga.sourceId, widget.manga.id);
    final usable = await _ai.isUsable;
    if (!mounted) return;
    setState(() {
      _metadata = cached;
      _aiUsable = usable;
      _loading = false;
    });
  }

  Future<void> _run() async {
    setState(() => _running = true);
    try {
      final result = await _ai.normalizeMetadata(widget.manga);
      if (!mounted) return;
      if (result == null) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('AI 整理失败，请稍后重试')),
        );
      } else {
        await _store.save(widget.manga.sourceId, widget.manga.id, result);
        if (!mounted) return;
        setState(() => _metadata = result);
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('AI 整理失败：$e')),
      );
    } finally {
      if (mounted) setState(() => _running = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    // While loading, or when AI is unusable and nothing cached, render nothing.
    if (_loading) return const SizedBox.shrink();
    if (!_aiUsable && _metadata == null) return const SizedBox.shrink();

    final theme = Theme.of(context);
    final meta = _metadata;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const Icon(Icons.auto_awesome, size: 16, color: Colors.deepPurple),
            const SizedBox(width: 6),
            Text(
              'AI 整理',
              style: theme.textTheme.titleSmall?.copyWith(
                color: Colors.deepPurple,
                fontWeight: FontWeight.w600,
              ),
            ),
            const Spacer(),
            if (_aiUsable)
              TextButton.icon(
                onPressed: _running ? null : _run,
                icon: _running
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.auto_fix_high, size: 16),
                label: Text(meta == null ? '生成' : '重新生成'),
              ),
          ],
        ),
        if (meta != null) ...[
          if (meta.originalTitle.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              '原作名：${meta.originalTitle}',
              style: theme.textTheme.bodySmall,
            ),
          ],
          if (meta.normalizedTags.isNotEmpty) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 4,
              children: meta.normalizedTags
                  .map((tag) => Chip(
                        label: Text(tag, style: const TextStyle(fontSize: 11)),
                        visualDensity: VisualDensity.compact,
                        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        backgroundColor:
                            Colors.deepPurple.withValues(alpha: 0.08),
                      ))
                  .toList(),
            ),
          ],
          if (meta.summary.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(meta.summary, style: theme.textTheme.bodySmall),
          ],
        ] else
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              '点击“生成”让 AI 归一化标签、提炼简介与原作名。',
              style: theme.textTheme.bodySmall?.copyWith(color: Colors.grey),
            ),
          ),
        const SizedBox(height: 16),
      ],
    );
  }
}
