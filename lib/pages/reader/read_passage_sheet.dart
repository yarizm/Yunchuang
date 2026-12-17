import 'package:flutter/material.dart';

import '../../models/reader_locator.dart';
import '../../services/reader_passage_search.dart';

typedef ReadPassageNote = ({
  String chapter,
  String excerpt,
  ReaderLocator locator,
});

typedef ReadPassageResult = ({
  PassageMatch? first,
  List<PassageMatch> recent,
  List<ReadPassageNote> notes,
});

class ReadPassageSheet extends StatelessWidget {
  const ReadPassageSheet({
    super.key,
    required this.query,
    required this.results,
  });

  final String query;
  final Future<ReadPassageResult> results;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SafeArea(
      child: FractionallySizedBox(
        heightFactor: 0.76,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('查前文', style: theme.textTheme.titleLarge),
              const SizedBox(height: 4),
              Text(query, maxLines: 1, overflow: TextOverflow.ellipsis),
              const Text('只查本书，截止到所选文字。无需联网。'),
              const SizedBox(height: 12),
              Expanded(
                child: FutureBuilder<ReadPassageResult>(
                  future: results,
                  builder: (context, snapshot) {
                    if (snapshot.hasError) {
                      return const Center(child: Text('无法读取前文，请关闭后重试。'));
                    }
                    final result = snapshot.data;
                    if (result == null) {
                      return const Center(child: CircularProgressIndicator());
                    }
                    final first = result.first;
                    if (first == null && result.notes.isEmpty) {
                      return const Center(child: Text('前文没有找到相关原文或笔记。'));
                    }
                    return ListView(
                      children: [
                        if (first != null) ...[
                          const Text('首次出现'),
                          _resultTile(
                            context,
                            first.title,
                            first.excerpt,
                            first.locator,
                          ),
                        ],
                        if (result.recent.isNotEmpty) ...[
                          const Divider(),
                          const Text('最近出现'),
                          for (final hit in result.recent)
                            _resultTile(
                              context,
                              hit.title,
                              hit.excerpt,
                              hit.locator,
                            ),
                        ],
                        if (result.notes.isNotEmpty) ...[
                          const Divider(),
                          const Text('相关笔记'),
                          for (final note in result.notes)
                            _resultTile(
                              context,
                              note.chapter,
                              note.excerpt,
                              note.locator,
                            ),
                        ],
                      ],
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _resultTile(
    BuildContext context,
    String title,
    String excerpt,
    ReaderLocator locator,
  ) => ListTile(
    contentPadding: EdgeInsets.zero,
    title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
    subtitle: Text(excerpt, maxLines: 3, overflow: TextOverflow.ellipsis),
    trailing: const Icon(Icons.chevron_right),
    onTap: () => Navigator.of(context).pop(locator),
  );
}
