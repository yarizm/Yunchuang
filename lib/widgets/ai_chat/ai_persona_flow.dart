import 'dart:async';

import 'package:flutter/material.dart';

import '../../database/app_database.dart';
import '../../providers/ai/ai_asset_service.dart';
import '../../providers/ai/ai_http.dart';
import '../../providers/ai/ai_provider.dart';
import 'ai_chat_controller.dart';
import 'character_name_dialog.dart';
import 'persona_editor_dialog.dart';
import 'persona_generated_dialog.dart';

/// 管理 AI 人格选择、创建/编辑、角色人格生成与检查点恢复的全部弹窗流程。
class AiPersonaFlow {
  final AiChatController controller;
  final BuildContext Function() readContext;
  final bool Function() isMounted;

  AIRequestCancellation? _activeCancellation;

  AiPersonaFlow({
    required this.controller,
    required this.readContext,
    required this.isMounted,
  });

  void dispose() {
    _activeCancellation?.cancel('AI 面板已关闭。');
    _activeCancellation = null;
  }

  Future<void> showPersonaSheet() async {
    try {
      await controller.refreshPersonas();
    } catch (error) {
      if (!isMounted()) return;
      _showSnackBar('加载人格列表失败：${describeAIError(error)}');
      return;
    }
    if (!isMounted()) return;
    final context = readContext();
    if (!context.mounted) return;
    final selectedPersona = controller.selectedPersona;
    final personas = controller.personas;
    final checkpoint = controller.characterPersonaCheckpoint;
    final bookId = controller.agentContext.bookId;

    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: SizedBox(
          height: MediaQuery.sizeOf(ctx).height * 0.72,
          child: Column(
            children: [
              ListTile(
                title: const Text('AI 人格'),
                subtitle: Text(selectedPersona?.name ?? '未启用人格'),
                trailing: IconButton(
                  icon: const Icon(Icons.add),
                  tooltip: '新建自定义人格',
                  onPressed: () {
                    Navigator.pop(ctx);
                    unawaited(createCustomPersona());
                  },
                ),
              ),
              const Divider(height: 1),
              ListTile(
                leading: const Icon(Icons.block),
                title: const Text('不使用人格'),
                selected: selectedPersona == null,
                onTap: () {
                  Navigator.pop(ctx);
                  unawaited(controller.selectPersona(null));
                },
              ),
              Expanded(
                child: ListView.builder(
                  itemCount: personas.length,
                  itemBuilder: (context, index) {
                    final persona = personas[index];
                    return ListTile(
                      leading: Icon(
                        persona.type == 'character'
                            ? Icons.theater_comedy
                            : Icons.person_outline,
                      ),
                      title: Text(persona.name),
                      subtitle: Text(persona.characterName ?? persona.type),
                      selected: selectedPersona?.id == persona.id,
                      onTap: () {
                        Navigator.pop(ctx);
                        unawaited(controller.selectPersona(persona));
                      },
                      trailing: IconButton(
                        tooltip: '查看和编辑人格',
                        icon: const Icon(Icons.edit_outlined, size: 20),
                        onPressed: () {
                          Navigator.pop(ctx);
                          unawaited(editPersona(persona));
                        },
                      ),
                    );
                  },
                ),
              ),
              if (checkpoint != null && checkpoint.bookId == bookId)
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
                  child: Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: () {
                            Navigator.pop(ctx);
                            unawaited(
                              generateCharacterPersona(resumeFrom: checkpoint),
                            );
                          },
                          icon: const Icon(Icons.play_arrow),
                          label: Text(
                            '继续生成“${checkpoint.characterName}”人格',
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      IconButton(
                        onPressed: () {
                          Navigator.pop(ctx);
                          unawaited(discardCharacterPersonaCheckpoint());
                        },
                        icon: const Icon(Icons.delete_outline),
                        tooltip: '放弃未完成生成',
                      ),
                    ],
                  ),
                ),
              if (bookId != null)
                Padding(
                  padding: const EdgeInsets.all(12),
                  child: FilledButton.icon(
                    onPressed: () {
                      Navigator.pop(ctx);
                      unawaited(generateCharacterPersona());
                    },
                    icon: const Icon(Icons.auto_awesome),
                    label: const Text('从当前书生成角色人格'),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> createCustomPersona() async {
    final nameCtrl = TextEditingController();
    final promptCtrl = TextEditingController();
    final result = await showDialog<bool>(
      context: readContext(),
      builder: (ctx) => AlertDialog(
        title: const Text('新建自定义人格'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: nameCtrl,
              maxLength: 100,
              decoration: const InputDecoration(labelText: '名称'),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: promptCtrl,
              minLines: 4,
              maxLines: 8,
              decoration: const InputDecoration(labelText: '系统提示词'),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    final name = nameCtrl.text.trim();
    final prompt = promptCtrl.text.trim();
    nameCtrl.dispose();
    promptCtrl.dispose();
    if (result != true || name.isEmpty || prompt.isEmpty || !isMounted()) {
      return;
    }
    await controller.createCustomPersona(name: name, systemPrompt: prompt);
  }

  Future<void> editPersona(
    AiPersona persona, {
    bool startInEditMode = false,
  }) async {
    final draft = await showPersonaEditorDialog(
      readContext(),
      persona: persona,
      startInEditMode: startInEditMode,
    );
    if (draft == null || !isMounted()) return;
    await controller.saveEditedPersona(
      persona.id,
      name: draft.name,
      systemPrompt: draft.systemPrompt,
      documentMarkdown: draft.documentMarkdown,
    );
  }

  Future<void> generateCharacterPersona({
    CharacterPersonaGenerationCheckpoint? resumeFrom,
  }) async {
    final bookId = controller.agentContext.bookId;
    if (bookId == null) return;
    final isResuming = resumeFrom != null;
    final characterName =
        resumeFrom?.characterName ?? await _askCharacterName(bookId);
    if (characterName == null || characterName.isEmpty || !isMounted()) return;

    late final CharacterPersonaGenerationEstimate estimate;
    try {
      final assetService = controller.assetService;
      final pendingPages =
          await assetService.pendingLocalContentPreparationPages(bookId);
      if (!isMounted()) return;
      if (pendingPages > 0) {
        final prepareConfirmed = await showDialog<bool>(
          context: readContext(),
          builder: (ctx) => AlertDialog(
            title: const Text('准备 PDF 正文'),
            content: Text(
              '当前 PDF 还有 $pendingPages 页尚未提取正文。为了完整搜索角色证据，'
              '需要先在本地读取并缓存这些页面。\n\n'
              '此步骤不会调用 AI、不消耗 token，也不会向 AI Provider 发送正文。',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('取消'),
              ),
              TextButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('开始准备'),
              ),
            ],
          ),
        );
        if (prepareConfirmed != true || !isMounted()) return;
        estimate = await _estimateCharacterPersonaWithProgress(
          assetService,
          bookId: bookId,
          characterName: characterName,
          pendingPages: pendingPages,
          resumeFrom: resumeFrom,
        );
      } else {
        estimate = await assetService.estimateCharacterPersonaGeneration(
          bookId: bookId,
          characterName: characterName,
          resumeFrom: resumeFrom,
        );
      }
    } on AIRequestCancelledException {
      if (!isMounted()) return;
      _showSnackBar('已取消 PDF 正文准备');
      return;
    } catch (error) {
      if (!isMounted()) return;
      _showSnackBar('无法开始生成：${describeAIError(error)}');
      return;
    }
    if (!isMounted()) return;

    final confirmed = await showDialog<bool>(
      context: readContext(),
      builder: (ctx) => AlertDialog(
        title: Text(isResuming ? '继续生成角色人格' : '生成角色人格'),
        content: Text(_characterPersonaEstimateText(estimate, isResuming)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('继续'),
          ),
        ],
      ),
    );
    if (confirmed != true || !isMounted()) return;

    final progress = ValueNotifier<String>(
      isResuming ? '准备从检查点继续...' : '准备生成角色人格...',
    );
    var latestCheckpoint = resumeFrom;
    var cancelled = false;
    final generationCancellation = AIRequestCancellation();
    _activeCancellation = generationCancellation;
    BuildContext? progressContext;
    final dialogReady = Completer<void>();
    final progressDialog = showDialog<void>(
      context: readContext(),
      barrierDismissible: false,
      builder: (ctx) {
        progressContext = ctx;
        if (!dialogReady.isCompleted) dialogReady.complete();
        return PopScope<void>(
          // Android 返回键原本会直接把进度框弹掉，再按一次就
          // 销毁 AI 面板并触发 dispose 中的取消。长任务只能通过
          // 明确的“取消”按钮中断，避免误操作丢掉最后一步。
          canPop: false,
          child: AlertDialog(
            title: const Text('生成角色人格'),
            content: ValueListenableBuilder<String>(
              valueListenable: progress,
              builder: (context, value, _) => Text(value),
            ),
            actions: [
              TextButton(
                onPressed: () {
                  cancelled = true;
                  generationCancellation.cancel('已取消角色人格生成。');
                  progress.value = '正在取消...';
                },
                child: const Text('取消'),
              ),
            ],
          ),
        );
      },
    );
    await dialogReady.future;

    AiPersona? generatedPersona;
    var generationSucceeded = false;
    String? terminalMessage;
    SnackBarAction? terminalAction;
    try {
      final personaId = await controller.assetService.generateCharacterPersona(
        bookId: bookId,
        characterName: characterName,
        onProgress: (status) => progress.value = status,
        shouldCancel: () => cancelled,
        cancellation: generationCancellation,
        estimate: estimate,
        resumeFrom: resumeFrom,
        onCheckpoint: (checkpoint) {
          latestCheckpoint = checkpoint;
          controller.setCharacterPersonaCheckpoint(checkpoint);
        },
      );
      generationSucceeded = true;
      controller.setCharacterPersonaCheckpoint(null);
      try {
        await controller.refreshPersonas();
      } catch (error) {
        terminalMessage = '角色人格已生成，但刷新列表失败：${describeAIError(error)}';
      }
      generatedPersona = controller.findPersona(personaId);
    } on AIAssetCancelledException {
      if (isMounted()) {
        controller.setCharacterPersonaCheckpoint(latestCheckpoint);
      }
      terminalMessage = '已取消角色人格生成，可稍后从检查点继续';
      terminalAction = _resumeGenerationAction(latestCheckpoint);
    } catch (error) {
      if (isMounted()) {
        controller.setCharacterPersonaCheckpoint(latestCheckpoint);
      }
      terminalMessage = '生成失败：${describeAIError(error)}';
      terminalAction = _resumeGenerationAction(latestCheckpoint);
    } finally {
      if (identical(_activeCancellation, generationCancellation)) {
        _activeCancellation = null;
      }
      final activeProgressContext = progressContext;
      if (activeProgressContext != null && activeProgressContext.mounted) {
        Navigator.of(activeProgressContext).pop();
      }
      await progressDialog;
      progress.dispose();
    }
    if (!isMounted()) return;
    if (terminalMessage != null) {
      ScaffoldMessenger.of(readContext()).showSnackBar(
        SnackBar(content: Text(terminalMessage), action: terminalAction),
      );
      return;
    }
    if (generationSucceeded) {
      await _showGeneratedPersonaSuccess(
        generatedPersona,
        fallbackName: '$characterName 人格',
      );
    }
  }

  Future<CharacterPersonaGenerationEstimate>
      _estimateCharacterPersonaWithProgress(
    AIAssetService assetService, {
    required int bookId,
    required String characterName,
    required int pendingPages,
    CharacterPersonaGenerationCheckpoint? resumeFrom,
  }) async {
    final cancellation = AIRequestCancellation();
    _activeCancellation = cancellation;
    final progress = ValueNotifier<String>(
      '正在准备 PDF 正文（0/$pendingPages 页）...',
    );
    BuildContext? progressContext;
    final dialogReady = Completer<void>();
    final progressDialog = showDialog<void>(
      context: readContext(),
      barrierDismissible: false,
      builder: (ctx) {
        progressContext = ctx;
        if (!dialogReady.isCompleted) dialogReady.complete();
        return PopScope<void>(
          canPop: false,
          child: AlertDialog(
            title: const Text('准备 PDF 正文'),
            content: ValueListenableBuilder<String>(
              valueListenable: progress,
              builder: (context, value, _) => Text(value),
            ),
            actions: [
              TextButton(
                onPressed: () {
                  cancellation.cancel('已取消 PDF 正文准备。');
                  progress.value = '正在取消...';
                },
                child: const Text('取消'),
              ),
            ],
          ),
        );
      },
    );
    await dialogReady.future;

    try {
      return await assetService.estimateCharacterPersonaGeneration(
        bookId: bookId,
        characterName: characterName,
        resumeFrom: resumeFrom,
        cancellation: cancellation,
        onProgress: (status) => progress.value = status,
      );
    } finally {
      if (identical(_activeCancellation, cancellation)) {
        _activeCancellation = null;
      }
      final activeProgressContext = progressContext;
      if (activeProgressContext != null && activeProgressContext.mounted) {
        Navigator.of(activeProgressContext).pop();
      }
      await progressDialog;
      progress.dispose();
    }
  }

  String _characterPersonaEstimateText(
    CharacterPersonaGenerationEstimate estimate,
    bool isResuming,
  ) {
    final scope = isResuming
        ? '已完成 ${estimate.completedEvidenceTasks}/${estimate.totalEvidenceTasks} 个正文片段，'
            '剩余 ${estimate.remainingEvidenceTasks} 个片段、约 ${_formatCharacterCount(estimate.remainingInputCharacters)}。'
        : '将在全书 ${estimate.totalChapters} 个章节中分析 '
            '${estimate.totalEvidenceTasks} 个片段，约 ${_formatCharacterCount(estimate.totalInputCharacters)}。'
            '其中 ${estimate.matchingChapters} 个章节直接出现角色名。';
    return '$scope\n\n正文片段及后续提炼结果会发送给 AI Provider，合并过程还会额外消耗 token。确定继续吗？';
  }

  String _formatCharacterCount(int count) {
    if (count < 10000) return '$count 字正文';
    return '${(count / 10000).toStringAsFixed(1)} 万字正文';
  }

  Future<void> _showGeneratedPersonaSuccess(
    AiPersona? persona, {
    required String fallbackName,
  }) async {
    final action = await showPersonaGeneratedDialog(
      readContext(),
      persona: persona,
      fallbackName: fallbackName,
    );
    if (!isMounted()) return;
    if (action == PersonaGeneratedAction.view && persona != null) {
      await editPersona(persona);
    } else if (action == PersonaGeneratedAction.use && persona != null) {
      await controller.selectPersona(
        persona,
        failurePrefix: '人格已启用，但保存选择失败：',
      );
    }
  }

  SnackBarAction? _resumeGenerationAction(
    CharacterPersonaGenerationCheckpoint? checkpoint,
  ) {
    if (checkpoint == null) return null;
    return SnackBarAction(
      label: '继续',
      onPressed: () =>
          unawaited(generateCharacterPersona(resumeFrom: checkpoint)),
    );
  }

  Future<void> discardCharacterPersonaCheckpoint() async {
    final checkpoint = controller.characterPersonaCheckpoint;
    if (checkpoint == null) return;
    final confirmed = await showDialog<bool>(
      context: readContext(),
      builder: (ctx) => AlertDialog(
        title: const Text('放弃未完成生成'),
        content: Text('将删除“${checkpoint.characterName}”人格的已保存进度。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('放弃'),
          ),
        ],
      ),
    );
    if (confirmed != true || !isMounted()) return;
    await controller.discardCharacterPersonaCheckpoint();
  }

  Future<String?> _askCharacterName(int bookId) {
    return showDialog<String>(
      context: readContext(),
      builder: (ctx) => CharacterNameDialog(
        discoverCharacters: (cancellation) =>
            controller.assetService.discoverMajorCharacters(
          bookId: bookId,
          cancellation: cancellation,
        ),
      ),
    );
  }

  void _showSnackBar(String message) {
    if (!isMounted()) return;
    ScaffoldMessenger.of(readContext()).showSnackBar(
      SnackBar(content: Text(message)),
    );
  }
}
