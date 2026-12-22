// 备注 + 提醒 / 待办：写了存得住、重新整理不丢、不算确认、不动原来的列表位置；页面上能点能写。
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:luyinka/analyze.dart';
import 'package:luyinka/confirm.dart';
import 'package:luyinka/home.dart';
import 'package:luyinka/library.dart';
import 'package:luyinka/note_doc.dart';
import 'package:luyinka/note_store.dart';
import 'package:luyinka/store.dart';
import 'package:luyinka/todo_note.dart';
import 'package:luyinka/todos.dart';

void main() {
  late Directory tmp;
  late Store store;

  setUpAll(() async {
    // 截图能看清字：有系统中文字体就用（没有也不影响测试）
    final cjk = File('${Platform.environment['HOME']}/Library/Fonts/NotoSansCJKsc-Regular.otf');
    if (cjk.existsSync()) {
      for (final fam in ['Roboto', 'PingFang SC', 'Songti SC', '.SF UI Text', 'sans-serif']) {
        await (FontLoader(fam)..addFont(cjk.readAsBytes().then(ByteData.sublistView))).load();
      }
    }
    final icons = File('/opt/homebrew/share/flutter/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf');
    if (icons.existsSync()) await (FontLoader('MaterialIcons')..addFont(icons.readAsBytes().then(ByteData.sublistView))).load();
  });

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('todonote');
    store = Store(Directory('${tmp.path}/app'))..lib = Library(Directory('${tmp.path}/资料'));
    await Directory('${tmp.path}/app/raw').create(recursive: true);
    await store.lib.ensure();
    final start = DateTime.now().subtract(const Duration(hours: 5)).toIso8601String().substring(0, 19);
    await store.putResult('rec1', {
      'start': start,
      'scenes': [
        {
          'id': 's1', 'start': start, 'end': start, 'category': '开会', 'title': '样板会', 'event': 'x', 'people': [], 'text': [], 'body': '',
          'actions': [
            {'t': '10:02:11', 'text': '把报价单发给王总', 'who': '我', 'said': '我把报价单发过去'},
            {'t': '10:30:00', 'text': '整理样品清单', 'who': '小李'},
          ],
          'reminders': [{'t': '10:40:00', 'text': '跟进合同', 'when': '下周三'}],
        },
      ],
    });
  });
  tearDown(() async {
    await store.save();
    try {
      await tmp.delete(recursive: true);
    } catch (_) {}
  });

  Todo todo(String text) => todosOf(store.scenes).firstWhere((t) => t.text == text);
  String day() => Directory('${store.lib.path}/每日').listSync().whereType<File>().map((f) => f.readAsStringSync()).join();

  test('没标过的：行动是待办、提醒是提醒', () {
    expect({for (final t in todosOf(store.scenes)) t.text: t.reminder}, {'跟进合同': true, '把报价单发给王总': false, '整理样品清单': false});
  });

  test('写备注、换类型：重开还在，进每日 md；不算确认；列表和下标不动', () async {
    await store.annotateTodo(todo('把报价单发给王总'), note: '先问预算\n再回');
    await store.annotateTodo(todo('把报价单发给王总'), reminder: true);
    await store.annotateTodo(todo('跟进合同'), reminder: false);
    await store.reload();
    final t = todo('把报价单发给王总');
    expect((t.note, t.reminder, t.kind, t.index), ('先问预算\n再回', true, 'actions', 0));
    expect(todo('跟进合同').reminder, isFalse);
    expect(pendingTodos(store.scenes).length, 3);
    expect(day(), contains('- [ ] 把报价单发给王总 · 备注：先问预算；再回'));
    final s = store.scenes.single;
    expect([for (final a in s.steps) a['text']], ['整理样品清单', '跟进合同']);
    expect([for (final a in s.reminds) a['text']], ['把报价单发给王总']);
    expect(legacyBody(s), contains('## 提醒事项\n\n- 把报价单发给王总 · 备注：先问预算；再回'));
    expect(todoReminderScript(t), contains(r'body:"先问预算\n再回\n来自小耳录音卡'));
    // 清空 = 删掉
    await store.annotateTodo(t, note: '');
    expect(rawOf(todo('把报价单发给王总')).containsKey('note'), isFalse);
  });

  test('重新整理：模型换了说法，备注和类型照样在；以前的归属纠正不受影响；不当拆事的例子', () async {
    await store.annotateTodo(todo('把报价单发给王总'), note: '第一版', reminder: true);
    await store.annotateTodo(todo('把报价单发给王总'), note: '第二版');
    await store.correctTodo(todo('把报价单发给王总'), 'owner', who: '小李');
    final a = applyFixes([{'t': '10:02:11', 'text': '发报价单给王总', 'who': '我'}], store.lib.fixesFor('rec1'), sceneId: 's1', sceneIds: {'s1'}).single;
    expect((a['note'], a['type'], a['who'], a['confirmed']), ('第二版', 'reminder', '小李', true));
    expect(store.lib.fixes().split('\n').length, 1);
    // 再套一遍已有录音：没变化
    expect(await store.applyStoredFixes(), 0);
  });

  test('重新整理后挪到另一个列表 / 没有纠正记录：carryNotes 只带给最像的一条', () {
    final old = jsonDecode(jsonEncode([{'actions': [{'text': '把报价单发给王总', 'note': '先问预算', 'type': 'todo'}], 'reminders': []}])) as List;
    final neu = jsonDecode(jsonEncode([
      {'actions': [{'text': '把报价单发给李总'}], 'reminders': [{'text': '报价单发给王总', 'when': '周五'}]},
    ])) as List;
    carryNotes(old, neu);
    expect(neu[0]['reminders'][0], {'text': '报价单发给王总', 'when': '周五', 'note': '先问预算', 'type': 'todo'});
    expect(neu[0]['actions'][0], {'text': '把报价单发给李总'});
  });

  test('合并两段：同一件事的备注不丢', () {
    final out = uniqTodos([{'text': '发报价单', 'note': 'A'}, {'text': '发报价单', 'note': 'B', 'type': 'reminder'}]);
    expect(out, [{'text': '发报价单', 'note': 'A\nB', 'type': 'reminder'}]);
    expect(dedupeActions([{'text': '发报价单', 'note': 'A'}], [{'text': '发报价单'}]).length, 1);
    expect(dedupeActions([{'text': '发报价单'}], [{'text': '发报价单'}]), isEmpty);
  });

  test('弹窗开着时重新整理过：按原文找回那件；没了就说没记上，不写到别的事上', () async {
    final t = todo('把报价单发给王总');
    final res = store.readResult('rec1')!;
    (res['scenes'] as List).first['actions'] = [{'text': '整理样品清单'}, {'text': '把报价单发给王总'}];
    await store.putResult('rec1', res);
    await store.annotateTodo(t, note: 'x');
    expect(todo('把报价单发给王总').note, 'x');
    expect(todo('整理样品清单').note, '');
    (res['scenes'] as List).first['actions'] = [{'text': '整理样品清单'}];
    await store.putResult('rec1', res);
    await expectLater(store.annotateTodo(t, note: 'y'), throwsStateError);
    expect(todo('整理样品清单').note, '');
  });

  test('笔记里来的事：备注和类型记在那一行上，改字、重算都还在，也能清掉', () async {
    await store.putNotes('rec1', '☐ 订场地', [LineMeta('n1')]);
    await store.annotateTodo(todo('订场地'), note: '要能投影', reminder: true);
    expect((todo('订场地').note, todo('订场地').reminder), ('要能投影', true));
    final meta = metaOf('☐ 订场地', store.readResult('rec1')!['notes_meta']);
    await store.putNotes('rec1', '☐ 订大场地', alignMeta('☐ 订场地', meta, '☐ 订大场地'));
    expect((todo('订大场地').note, todo('订大场地').reminder), ('要能投影', true));
    await store.setTodoDone(todo('订大场地'), true);
    expect(todo('订大场地').note, '要能投影');
    await store.annotateTodo(todo('订大场地'), note: '');
    expect(todo('订大场地').note, '');
  });

  Future<void> until(WidgetTester tester, bool Function() ok) async {
    for (var i = 0; i < 100 && (!ok() || find.byType(CircularProgressIndicator).evaluate().isNotEmpty); i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump();
    }
    await tester.pumpAndSettle();
  }

  Future<void> writeOne(WidgetTester tester, Finder button, String shot) async {
    await tester.tap(button);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, '先问清楚预算再回，别直接报总价');
    await tester.pump();
    if (Platform.environment['SHOT'] != null) await expectLater(find.byType(MaterialApp), matchesGoldenFile('/tmp/todonote/$shot-弹窗.png'));
    await tester.tap(find.text('存'));
    await until(tester, () => find.byType(NoteLine).evaluate().isNotEmpty); // 等备注行出来，别把输入框里的字当成存好了
    expect(find.text('先问清楚预算再回，别直接报总价'), findsOneWidget);
  }

  for (final (name, size) in [('电脑', const Size(1100, 800)), ('手机', const Size(390, 780))]) {
    testWidgets('待确认页（$name）：点标签换提醒，写备注，卡片还在', (tester) async {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async => null);
      await tester.binding.setSurfaceSize(size);
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: ConfirmView(store: store))));
      await tester.pump();
      expect(find.text('提醒'), findsOneWidget);
      await tester.tap(find.text('待办').first);
      await until(tester, () => find.text('提醒').evaluate().length == 2);
      expect(find.text('提醒'), findsNWidgets(2));
      await writeOne(tester, find.text('写备注').first, '待确认-$name');
      expect(find.text('改备注'), findsOneWidget);
      expect(find.text('还有 3 件'), findsOneWidget);
      if (Platform.environment['SHOT'] != null) await expectLater(find.byType(MaterialApp), matchesGoldenFile('/tmp/todonote/待确认-$name.png'));
    });

    testWidgets('待办页（$name）：分提醒 / 待办两组，换标签就换组，写备注', (tester) async {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async => null);
      await tester.binding.setSurfaceSize(size);
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: ListenableBuilder( // 跟首页一样：数据一变整栏重画
            listenable: store,
            builder: (_, _) => TodoColumn(store: store, scenes: store.scenes, selected: null, onPick: (_) {}),
          ),
        ),
      ));
      await tester.pump();
      expect(find.text('1 件是提醒'), findsOneWidget);
      await writeOne(tester, find.text('写备注').first, '待办-$name');
      await tester.tap(find.text('待办').last); // 最后一条的标签
      await until(tester, () => find.text('2 件是提醒').evaluate().isNotEmpty);
      expect(find.text('2 件是提醒'), findsOneWidget);
      if (Platform.environment['SHOT'] != null) await expectLater(find.byType(MaterialApp), matchesGoldenFile('/tmp/todonote/待办-$name.png'));
    });
  }
}
