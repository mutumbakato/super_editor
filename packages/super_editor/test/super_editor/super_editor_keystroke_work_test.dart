import "package:flutter/material.dart";
import "package:flutter/services.dart";
import "package:flutter_test/flutter_test.dart";
import "package:super_editor/super_editor.dart";

/// A keystroke in a long document builds and styles the nodes it changed (and, for styles that
/// look at neighbours, the nodes beside them), not every node in the document.
void main() {
  group("A keystroke in a long document", () {
    testWidgets("builds and styles only the changed node and its neighbours", (tester) async {
      final w = await _pumpLong(tester, paragraphs: 1500);
      final sw = Stopwatch()..start();
      for (var k = 0; k < 40; k++) {
        await _type(tester, w, "x");
      }
      // ignore: avoid_print
      print("KEYSTROKE ${(sw.elapsedMicroseconds / 40 / 1000).toStringAsFixed(2)} ms per keystroke (debug, ${w.doc.nodeCount} nodes)");

      w.reset();
      await _type(tester, w, "b");
      expect(w.built, lessThanOrEqualTo(3), reason: "view models built for one keystroke");
      expect(w.styled, lessThanOrEqualTo(3), reason: "nodes the stylesheet styled for one keystroke");
      expect(_text(w, w.typedInto), endsWith("xb"));
    });

    testWidgets("a caret move styles only the nodes it leaves and enters", (tester) async {
      final w = await _pumpLong(tester, paragraphs: 1500);
      await _type(tester, w, "a");
      w.reset();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      expect(w.built, 0);
      expect(w.styled, 0, reason: "selection changes restyle nothing in the stylesheet");
    });
  });

  testWidgets("each component paints into its own layer, so a keystroke repaints only its node", (tester) async {
    final w = await _pumpLong(tester, paragraphs: 20);
    final layout = w.layoutKey.currentContext!.findRenderObject()!;
    for (final vm in w.presenter().viewModel.componentViewModels) {
      final key = (w.layoutKey.currentState! as DocumentLayout).getComponentByNodeId(vm.nodeId)! as State;
      RenderObject? r = key.context.findRenderObject();
      var bounded = false;
      while (r != null && r != layout) {
        if (r.isRepaintBoundary) {
          bounded = true;
          break;
        }
        r = r.parent;
      }
      expect(bounded, isTrue, reason: "node ${vm.nodeId} paints with the rest of the document");
    }
  });

  group("Kept view models stay right", () {
    testWidgets("ordered list numbers follow an item taken out above", (tester) async {
      final doc = MutableDocument(
        nodes: [
          for (var k = 0; k < 4; k++) ListItemNode.ordered(id: "li$k", text: AttributedText("item $k")),
          ParagraphNode(id: "p", text: AttributedText("after")),
        ],
      );
      final w = await _pump(tester, doc);
      expect(_ordinals(w), [1, 2, 3, 4]);
      w.editor.execute([DeleteNodeRequest(nodeId: "li1")]);
      await tester.pump();
      expect(_ordinals(w), [1, 2, 3]);
      w.editor.execute([
        InsertNodeAtIndexRequest(
          nodeIndex: 0,
          newNode: ListItemNode.ordered(id: "new", text: AttributedText("new")),
        ),
      ]);
      await tester.pump();
      expect(_ordinals(w), [1, 2, 3, 4]);
      // A list item made a paragraph splits the list: the ones under it start again.
      w.editor.execute([ConvertListItemToParagraphRequest(nodeId: "li2")]);
      await tester.pump();
      expect(_ordinals(w), [1, 2, 1]);
    });

    testWidgets("a style that looks at the node above follows it", (tester) async {
      final doc = MutableDocument(
        nodes: [
          ParagraphNode(id: "a", text: AttributedText("above")),
          ParagraphNode(id: "b", text: AttributedText("below")),
        ],
      );
      final w = await _pump(
        tester,
        doc,
        rules: [
          StyleRule(
            const BlockSelector("paragraph").after("header1"),
            (doc, node) => {Styles.padding: const CascadingPadding.only(top: 40)},
          ),
        ],
      );
      double top() => (w.presenter().viewModel.getComponentViewModelByNodeId("b")!.padding as EdgeInsets).top;
      final before = top();
      w.editor.execute([ChangeParagraphBlockTypeRequest(nodeId: "a", blockType: header1Attribution)]);
      await tester.pump();
      expect(top(), 40);
      w.editor.execute([ChangeParagraphBlockTypeRequest(nodeId: "a", blockType: paragraphAttribution)]);
      await tester.pump();
      expect(top(), before);
    });

    testWidgets("undo brings back the view models of what it puts back", (tester) async {
      final doc = MutableDocument(
        nodes: [
          ParagraphNode(id: "a", text: AttributedText("one")),
          ParagraphNode(id: "b", text: AttributedText("two")),
        ],
      );
      final w = await _pump(tester, doc);
      w.editor.execute([
        ChangeSelectionRequest(
          const DocumentSelection.collapsed(
            position: DocumentPosition(nodeId: "a", nodePosition: TextNodePosition(offset: 3)),
          ),
          SelectionChangeType.placeCaret,
          SelectionReason.userInteraction,
        ),
      ]);
      await tester.pump();
      w.typedInto = "a";
      await _type(tester, w, "!");
      expect(_text(w, "a"), "one!");
      w.editor.undo();
      await tester.pump();
      expect(_text(w, "a"), "one");
      w.editor.redo();
      await tester.pump();
      expect(_text(w, "a"), "one!");
    });

    testWidgets("the selection shows where it is after a keystroke and a move", (tester) async {
      final doc = MutableDocument(
        nodes: [
          ParagraphNode(id: "a", text: AttributedText("one")),
          ParagraphNode(id: "b", text: AttributedText("two")),
        ],
      );
      final w = await _pump(tester, doc);
      w.editor.execute([
        ChangeSelectionRequest(
          const DocumentSelection(
            base: DocumentPosition(nodeId: "a", nodePosition: TextNodePosition(offset: 1)),
            extent: DocumentPosition(nodeId: "b", nodePosition: TextNodePosition(offset: 2)),
          ),
          SelectionChangeType.expandSelection,
          SelectionReason.userInteraction,
        ),
      ]);
      await tester.pump();
      TextSelection? sel(String id) =>
          (w.presenter().viewModel.getComponentViewModelByNodeId(id)! as TextComponentViewModel).selection;
      expect(sel("a"), const TextSelection(baseOffset: 1, extentOffset: 3));
      expect(sel("b"), const TextSelection(baseOffset: 0, extentOffset: 2));
      w.editor.execute([
        ChangeSelectionRequest(
          const DocumentSelection.collapsed(
            position: DocumentPosition(nodeId: "b", nodePosition: TextNodePosition(offset: 1)),
          ),
          SelectionChangeType.placeCaret,
          SelectionReason.userInteraction,
        ),
      ]);
      await tester.pump();
      expect(sel("a"), isNull);
      expect(sel("b"), const TextSelection.collapsed(offset: 1));
    });
  });
}

class _World {
  _World(this.doc, this.editor, this.layoutKey);
  final MutableDocument doc;
  final Editor editor;
  final GlobalKey layoutKey;
  var built = 0, styled = 0;
  late String typedInto;
  void reset() => built = styled = 0;
  SingleColumnLayoutPresenter presenter() => (layoutKey.currentWidget! as SingleColumnDocumentLayout).presenter;
}

class _CountingBuilder implements ComponentBuilder {
  _CountingBuilder(this.inner, this.w);
  final ComponentBuilder inner;
  final _World Function() w;
  @override
  SingleColumnLayoutComponentViewModel? createViewModel(Document document, DocumentNode node) {
    final vm = inner.createViewModel(document, node);
    if (vm != null) w().built++;
    return vm;
  }

  @override
  Widget? createComponent(
    SingleColumnDocumentComponentContext componentContext,
    SingleColumnLayoutComponentViewModel componentViewModel,
  ) => inner.createComponent(componentContext, componentViewModel);
}

Future<_World> _pumpLong(WidgetTester tester, {required int paragraphs}) async {
  final doc = MutableDocument(
    nodes: [
      for (var k = 0; k < paragraphs; k++) ...[
        ParagraphNode(
          id: "p$k",
          text: AttributedText("Paragraph $k has some words in it, enough to wrap onto a second row at most widths."),
        ),
        ParagraphNode(id: "e$k", text: AttributedText("")),
      ],
    ],
  );
  final w = await _pump(tester, doc);
  w.editor.execute([
    ChangeSelectionRequest(
      DocumentSelection.collapsed(
        position: DocumentPosition(
          nodeId: "p3",
          nodePosition: TextNodePosition(offset: (doc.getNodeById("p3")! as TextNode).text.length),
        ),
      ),
      SelectionChangeType.placeCaret,
      SelectionReason.userInteraction,
    ),
  ]);
  w.typedInto = "p3";
  await tester.pump();
  return w;
}

Future<_World> _pump(WidgetTester tester, MutableDocument doc, {List<StyleRule> rules = const []}) async {
  final composer = MutableDocumentComposer();
  final editor = createDefaultDocumentEditor(document: doc, composer: composer, isHistoryEnabled: true);
  final layoutKey = GlobalKey();
  late _World w;
  w = _World(doc, editor, layoutKey);
  final focus = FocusNode();
  addTearDown(focus.dispose);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SuperEditor(
          editor: editor,
          focusNode: focus,
          autofocus: true,
          documentLayoutKey: layoutKey,
          inputSource: TextInputSource.keyboard,
          componentBuilders: [
            for (final b in [...defaultComponentBuilders, TaskComponentBuilder(editor)]) _CountingBuilder(b, () => w),
          ],
          stylesheet: defaultStylesheet.copyWith(
            addRulesAfter: [
              ...rules,
              StyleRule(BlockSelector.all, (doc, node) {
                w.styled++;
                return const {};
              }),
            ],
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  return w;
}

Future<void> _type(WidgetTester tester, _World w, String s) async {
  w.editor.execute([
    InsertTextRequest(documentPosition: w.editor.composer.selection!.extent, textToInsert: s, attributions: {}),
  ]);
  await tester.pump();
}

String _text(_World w, String id) => (w.doc.getNodeById(id)! as TextNode).text.toPlainText();

List<int> _ordinals(_World w) => [
  for (final vm in w.presenter().viewModel.componentViewModels)
    if (vm is OrderedListItemComponentViewModel) vm.ordinalValue ?? -1,
];
