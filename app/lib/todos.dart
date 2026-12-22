// 总待办：所有场景的 actions（要做的事）+ reminders（到点提醒），能打勾、能放进 Mac 的「提醒事项」。
// 我能给每条写备注（note）、改它是提醒还是待办（type: reminder / todo）。只加字段、不挪列表：挪了会打乱台账里的位置。
// 打勾存在那一条里（done: true），写回 .xiaoer/<录音>.json，每日/<日>.md 里跟着变成 - [x]。
import 'dart:io';

import 'analyze.dart';
import 'store.dart';
import 'templates.dart' show shownWho;

class Todo {
  final Scene scene;
  final String kind; // actions / reminders
  final int index; // 在那一段 [kind] 列表里的位置
  final String text, who, when;
  final bool done;
  final String note; // 我写的备注
  final bool reminder; // 提醒 / 待办：我标过的听我的，没标的看它在哪个列表
  const Todo(this.scene, this.kind, this.index,
      {required this.text, this.who = '', this.when = '', this.done = false, this.note = '', bool? reminder})
      : reminder = reminder ?? kind == 'reminders';

  /// 有说什么时候的（按原话显示）。
  bool get timed => when.isNotEmpty;

  /// 来源：10/18 14:00 · 段标题
  String get source => '${scene.start.month}/${scene.start.day} ${_p2(scene.start.hour)}:${_p2(scene.start.minute)} · ${scene.title}';
}

/// 这条是提醒还是待办：我标过的（type）听我的，没标的看它在哪个列表。
bool isReminder(String kind, Map m) => switch (m['type']) { 'reminder' => true, 'todo' => false, _ => kind == 'reminders' };

/// 所有段的待办，新的段在前；同一段里先提醒、后行动。
List<Todo> todosOf(List<Scene> scenes) {
  final sorted = [...scenes]..sort((a, b) => b.start.compareTo(a.start));
  return [
    for (final s in sorted)
      for (final kind in const ['reminders', 'actions'])
        for (final (i, m) in s.pairs(kind).indexed)
          if ('${m['text'] ?? ''}'.trim().isNotEmpty && m['dismissed'] != true)
            Todo(s, kind, i,
                text: '${m['text']}'.trim(),
                who: '${m['who'] ?? ''}'.trim(),
                when: '${m['when'] ?? ''}'.trim(),
                done: m['done'] == true,
                note: '${m['note'] ?? ''}'.trim(),
                reminder: isReminder(kind, m)),
  ];
}

/// 一条待办在那一段里的原始记录（带 said / speaker / project / confirmed 这些）。
Map<String, dynamic> rawOf(Todo t) {
  final l = t.scene.pairs(t.kind);
  return t.index < l.length ? l[t.index] : const {};
}

/// 待确认：最近 [days] 天拆出来、还没确认过、没打勾、没撇掉的事，新的段在前。
List<Todo> pendingTodos(List<Scene> scenes, {int days = 14, DateTime? now}) {
  final since = (now ?? DateTime.now()).subtract(Duration(days: days));
  return [
    for (final t in todosOf(scenes))
      if (!t.done && t.scene.start.isAfter(since) && rawOf(t)['confirmed'] != true) t,
  ];
}

/// 一件事写成一行：做什么（谁）（什么时候） · 备注：…
String todoLine(Map a) {
  final who = shownWho(a['who']), when = '${a['when'] ?? ''}';
  return '${a['text']}${who.isEmpty ? '' : '（$who）'}${when.isEmpty ? '' : '（$when）'}${noteTail(a)}';
}

/// 我写的备注接在一行后面（换行压成「；」，不撑破清单）；没写就是空。
String noteTail(Map a) {
  final n = '${a['note'] ?? ''}'.trim().replaceAll(RegExp(r'\s*\n\s*'), '；');
  return n.isEmpty ? '' : ' · 备注：$n';
}

/// 重新整理一条录音后：旧条目里打过勾的，按字面相似（跟 dedupeActions 同一个判断）把勾带到新条目上。
void carryDone(List oldScenes, List newScenes) {
  final doneTexts = [
    for (final s in oldScenes)
      if (s is Map)
        for (final kind in const ['actions', 'reminders'])
          for (final m in (s[kind] as List? ?? const []))
            if (m is Map && m['done'] == true) '${m['text'] ?? ''}',
  ];
  if (doneTexts.isEmpty) return;
  for (final s in newScenes) {
    if (s is! Map<String, dynamic>) continue;
    for (final kind in const ['actions', 'reminders']) {
      final l = s[kind];
      if (l is! List) continue;
      s[kind] = [
        for (final m in l)
          // 笔记里来的勾以笔记为准，不按字面带
          if (m is Map && m['from'] != 'note' && doneTexts.any((t) => sameTodo(t, '${m['text'] ?? ''}')))
            Map<String, dynamic>.from(m)..['done'] = true
          else
            m,
      ];
    }
  }
}

/// 重新整理一条录音后：我写的备注、标的提醒 / 待办带到新条目上（模型换了说法、或挪到另一个列表也跟得上）。
/// 一条旧的只带给最像的那一条；新条目已经有的（纠正记录套上去的）不动。
void carryNotes(List oldScenes, List newScenes) {
  Iterable<Map> items(List scenes) => [
        for (final s in scenes)
          if (s is Map)
            for (final kind in const ['actions', 'reminders'])
              for (final m in (s[kind] as List? ?? const []))
                if (m is Map && m['from'] != 'note') m, // 笔记里来的记在笔记那一行上
      ];
  final target = Map<Map, Map<String, dynamic>>.identity(); // 新条目 → 要加上的字段（按对象认）
  final fresh = items(newScenes).toList();
  for (final o in items(oldScenes)) {
    final add = {for (final k in const ['note', 'type']) if ('${o[k] ?? ''}'.isNotEmpty) k: o[k]};
    if (add.isEmpty) continue;
    Map? best;
    var top = 0.0;
    for (final n in fresh) {
      if (target.containsKey(n) || !sameTodo('${o['text']}', '${n['text']}')) continue;
      final s = todoLikeness('${o['text']}', '${n['text']}');
      if (s > top) (best, top) = (n, s);
    }
    if (best != null) target[best] = add;
  }
  if (target.isEmpty) return;
  for (final s in newScenes) {
    if (s is! Map<String, dynamic>) continue;
    for (final kind in const ['actions', 'reminders']) {
      final l = s[kind];
      if (l is! List) continue;
      s[kind] = [for (final m in l) target[m] == null ? m : {...target[m]!, ...Map<String, dynamic>.from(m as Map)}];
    }
  }
}

// ───────── 「什么时候」的原话 → 具体日期 ─────────

const _cnDigits = {'零': 0, '〇': 0, '一': 1, '二': 2, '两': 2, '三': 3, '四': 4, '五': 5, '六': 6, '七': 7, '八': 8, '九': 9};

/// 阿拉伯数字或「三」「十二」「二十五」这样的中文数字。
int? _num(String s) {
  final d = int.tryParse(s);
  if (d != null) return d;
  if (s.isEmpty) return null;
  if (!s.contains('十')) return s.length == 1 ? _cnDigits[s] : null;
  final p = s.split('十');
  if (p.length != 2) return null;
  final tens = p[0].isEmpty ? 1 : _cnDigits[p[0]];
  final ones = p[1].isEmpty ? 0 : _cnDigits[p[1]];
  return tens == null || ones == null ? null : tens * 10 + ones;
}

const _n = r'(\d{1,2}|[一二两三四五六七八九十]{1,3})';
const _weekdays = {'一': 1, '二': 2, '三': 3, '四': 4, '五': 5, '六': 6, '日': 7, '天': 7, '末': 6};

/// 待办里「什么时候」的原话 → 具体时刻；说不出哪一天的（「尽快」「月底」「下周」）返回 null。
/// 相对的说法（明天、下周三）按这段录音那天 [base] 算。说了日子没说钟点的，算早上 9 点。
DateTime? parseWhen(String when, DateTime base) {
  final w = when.trim();
  if (w.isEmpty) return null;
  final b = DateTime(base.year, base.month, base.day);
  DateTime? day;
  final md = RegExp('(?:(\\d{4})年)?$_n月$_n[日号]').firstMatch(w) ??
      RegExp(r'(?:(\d{4})[-/.])?(\d{1,2})[-/.](\d{1,2})(?![\d.:：])').firstMatch(w);
  if (md != null) {
    final mo = _num(md[2]!), d = _num(md[3]!);
    if (mo != null && d != null && mo >= 1 && mo <= 12 && d >= 1 && d <= 31) {
      var y = md[1] != null ? int.parse(md[1]!) : b.year;
      var x = DateTime(y, mo, d);
      if (x.month != mo) return null; // 2 月 30 日之类
      // 没写年份、算出来比录音那天早半年以上：说的是明年（12 月底说「1 月 5 号」）
      if (md[1] == null && b.difference(x).inDays > 180) x = DateTime(++y, mo, d);
      day = x;
    }
  } else if (w.contains('大后天')) {
    day = b.add(const Duration(days: 3));
  } else if (w.contains('后天')) {
    day = b.add(const Duration(days: 2));
  } else if (RegExp(r'明[天日早晚儿]').hasMatch(w)) {
    day = b.add(const Duration(days: 1));
  } else if (RegExp(r'今[天日早晚儿]').hasMatch(w)) {
    day = b;
  } else {
    final wk = RegExp(r'(下下|下个?|这个?|本)?(?:周|星期|礼拜)([一二三四五六日天末])').firstMatch(w);
    if (wk != null) {
      final monday = b.subtract(Duration(days: b.weekday - 1));
      final pre = wk[1] ?? '';
      final shift = pre.startsWith('下下') ? 14 : (pre.startsWith('下') ? 7 : 0);
      var x = monday.add(Duration(days: shift + _weekdays[wk[2]]! - 1));
      // 只说「周五」、这周的周五已经过了：说的是下周五
      if (pre.isEmpty && x.isBefore(b)) x = x.add(const Duration(days: 7));
      day = DateTime(x.year, x.month, x.day);
    }
  }
  if (day == null) return null;
  var hour = 9, minute = 0;
  final t = RegExp('(凌晨|上午|早上|早晨|早|中午|下午|傍晚|晚上|夜里|晚)?$_n[点:：时](半|\\d{1,2})?').firstMatch(w);
  if (t != null) {
    final h = _num(t[2]!);
    if (h != null && h <= 24) {
      hour = h % 24;
      minute = t[3] == '半' ? 30 : (int.tryParse(t[3] ?? '') ?? 0).clamp(0, 59);
      final p = t[1] ?? '';
      if (['下午', '傍晚', '晚上', '夜里', '晚'].contains(p) && hour < 12) hour += 12;
      if (p == '中午' && hour < 6) hour += 12;
    }
  } else if (RegExp(r'下午').hasMatch(w)) {
    hour = 14;
  } else if (RegExp(r'晚').hasMatch(w)) {
    hour = 20;
  }
  return DateTime(day.year, day.month, day.day, hour, minute);
}

// ───────── 放进 Mac 的「提醒事项」 ─────────

/// AppleScript 字符串字面量（带两头的引号）：反斜杠、引号、换行都转义。
String appleString(String s) =>
    '"${s.replaceAll('\\', '\\\\').replaceAll('"', '\\"').replaceAll('\r\n', '\n').replaceAll('\r', '\n').replaceAll('\n', '\\n').replaceAll('\t', '\\t')}"';

/// 在「提醒事项」默认列表里建一条的 AppleScript。[due] 有才设提醒日期。
String reminderScript({required String title, String note = '', DateTime? due}) {
  final b = StringBuffer();
  if (due != null) {
    // 先把日设成 1 再改年月日：不然今天是 31 号时改成 2 月会溢出到 3 月
    b
      ..writeln('set d to current date')
      ..writeln('set day of d to 1')
      ..writeln('set year of d to ${due.year}')
      ..writeln('set month of d to ${due.month}')
      ..writeln('set day of d to ${due.day}')
      ..writeln('set time of d to ${due.hour * 3600 + due.minute * 60}');
  }
  final props = [
    'name:${appleString(title)}',
    if (note.isNotEmpty) 'body:${appleString(note)}',
    if (due != null) ...['due date:d', 'remind me date:d'],
  ].join(', ');
  b
    ..writeln('tell application "Reminders"')
    ..writeln('  tell default list')
    ..writeln('    make new reminder with properties {$props}')
    ..writeln('  end tell')
    ..writeln('end tell');
  return b.toString();
}

/// 一条待办 → 提醒事项的脚本（标题 = 待办原文；备注 = 我写的备注 + 来源 + 什么时候的原话）。
String todoReminderScript(Todo t) => reminderScript(
      title: t.text,
      note: [if (t.note.isNotEmpty) t.note, '来自小耳录音卡：${t.source}', if (t.who.isNotEmpty) '谁去做：${t.who}', if (t.when.isNotEmpty) '什么时候：${t.when}'].join('\n'),
      due: parseWhen(t.when, t.scene.start),
    );

/// 真的建一条（只在 Mac 上）。成功返回 null，失败返回给人看的原因。
Future<String?> addToReminders(Todo t, {Future<ProcessResult> Function(String script)? run}) async {
  try {
    final r = await (run ?? (s) => Process.run('osascript', ['-e', s]))(todoReminderScript(t));
    if (r.exitCode == 0) return null;
    final err = '${r.stderr}'.trim();
    if (err.contains('-1743') || err.contains('Not authorized') || err.contains('不允许')) {
      return '没权限：到「系统设置 → 隐私与安全性 → 自动化」里，允许小耳录音卡控制「提醒事项」';
    }
    return err.isEmpty ? '提醒事项没建成（退出码 ${r.exitCode}）' : '提醒事项没建成：$err';
  } catch (e) {
    return '提醒事项没建成：$e';
  }
}

String _p2(int n) => n.toString().padLeft(2, '0');
