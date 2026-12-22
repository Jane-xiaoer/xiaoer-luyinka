// 待办上的两样小东西（待确认、待办两页共用）：「提醒 / 待办」标签（点一下互换）和备注（写、改、清空）。
import 'package:flutter/material.dart';

import 'store.dart';
import 'theme.dart';
import 'todos.dart';

/// 「提醒 / 待办」标签，点一下换成另一种。
class TypePill extends StatelessWidget {
  final bool reminder;
  final VoidCallback? onTap;
  const TypePill({super.key, required this.reminder, this.onTap});

  @override
  Widget build(BuildContext context) {
    final c = reminder ? K.accent : K.todo;
    return Tooltip(
      message: reminder ? '点一下改成待办' : '点一下改成提醒',
      child: InkWell(
        borderRadius: BorderRadius.circular(6),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
          decoration: BoxDecoration(color: c.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(6)),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(reminder ? Icons.alarm : Icons.check_box_outlined, size: 12, color: c),
            const SizedBox(width: 3),
            Text(reminder ? '提醒' : '待办', style: TextStyle(fontSize: 12, height: 1.3, color: c)),
            Icon(Icons.swap_horiz, size: 12, color: c.withValues(alpha: 0.6)),
          ]),
        ),
      ),
    );
  }
}

/// 写了的备注，点了改。
class NoteLine extends StatelessWidget {
  final String note;
  final VoidCallback? onTap;
  const NoteLine(this.note, {super.key, this.onTap});

  @override
  Widget build(BuildContext context) => Tooltip(
        message: '点一下改备注',
        child: InkWell(
          borderRadius: BorderRadius.circular(6),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 2),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Padding(padding: const EdgeInsets.only(top: 3), child: Icon(Icons.sticky_note_2_outlined, size: 13, color: K.mute)),
              const SizedBox(width: 4),
              Expanded(child: Text(note, style: TextStyle(fontSize: 13, height: 1.5, color: K.ink))),
            ]),
          ),
        ),
      );
}

/// 弹窗写备注。点「算了」或点外面返回 null（不改）；清空再存 = 删掉备注。
Future<String?> askNote(BuildContext context, Todo t) =>
    showDialog<String>(context: context, builder: (_) => _NoteDialog(t));

class _NoteDialog extends StatefulWidget {
  final Todo todo;
  const _NoteDialog(this.todo);
  @override
  State<_NoteDialog> createState() => _NoteDialogState();
}

class _NoteDialogState extends State<_NoteDialog> {
  late final _c = TextEditingController(text: widget.todo.note);

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('备注'),
        content: SizedBox(
          width: 420,
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(widget.todo.text, maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13.5, color: K.mute)),
            const SizedBox(height: 10),
            TextField(
              controller: _c, autofocus: true, minLines: 3, maxLines: 8,
              decoration: const InputDecoration(hintText: '比如：先问清楚预算再回', border: OutlineInputBorder()),
            ),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('算了')),
          FilledButton(onPressed: () => Navigator.pop(context, _c.text.trim()), child: const Text('存')),
        ],
      );
}

/// 改备注 / 换类型，返回给人看的一句话（空 = 成了，不用说）。
Future<String> annotate(Store store, Todo t, {String? note, bool? reminder}) async {
  try {
    await store.annotateTodo(t, note: note, reminder: reminder);
    return '';
  } catch (e) {
    return '没记上：${e is StateError ? e.message : e}';
  }
}
