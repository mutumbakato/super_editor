import "package:flutter/rendering.dart";
import "package:flutter/services.dart";
import "package:flutter_test/flutter_test.dart";
import "package:material_ui/material_ui.dart";
import "package:super_editor/super_editor.dart";

/// The editor is described to screen readers as one multiline text field: its document's
/// text, the selection within it, and the actions a text field has.
void main() {
  group("SuperEditor semantics", () {
    testWidgets("is one multiline text field whose value is the document's text", (tester) async {
      final handle = tester.ensureSemantics();
      final e = await _pump(tester);

      expect(
        _node(tester),
        isSemantics(
          isTextField: true,
          isMultiline: true,
          isEnabled: true,
          isFocused: false,
          value: "Title\nFirst paragraph with bold words.\nan item\nA cat\n\nlast",
          hasTapAction: true,
        ),
      );
      // The content isn't also described paragraph by paragraph.
      expect(find.bySemanticsLabel(RegExp("First paragraph")), findsNothing);
      expect(e.focus.hasFocus, isFalse);

      handle.dispose();
    });

    testWidgets("gives each node the app's label: before a text node's text, and for any other node", (tester) async {
      final handle = tester.ensureSemantics();
      await _pump(
        tester,
        labeler: (document, node) {
          return switch (node) {
            ListItemNode() => "• ",
            HorizontalRuleNode() => "line",
            _ => defaultDocumentNodeSemanticsLabeler(document, node),
          };
        },
      );

      expect(
        _node(tester).getSemanticsData().value,
        "Title\nFirst paragraph with bold words.\n• an item\nA cat\nline\nlast",
      );

      handle.dispose();
    });

    testWidgets("reports focus and the selection, and follows them", (tester) async {
      final handle = tester.ensureSemantics();
      final e = await _pump(tester);

      _act(tester, SemanticsAction.tap);
      await tester.pump();
      expect(e.focus.hasFocus, isTrue);

      e.select(const _At("p1", 6), const _At("p1", 15));
      await tester.pump();
      var data = _node(tester).getSemanticsData();
      expect(_node(tester), isSemantics(isFocused: true));
      expect(data.textSelection, const TextSelection(baseOffset: 12, extentOffset: 21));
      expect(data.value.substring(12, 21), "paragraph");

      // In a list item, and on either side of an image.
      e.select(const _At("li", 3), const _At("li", 3));
      await tester.pump();
      expect(_node(tester).getSemanticsData().textSelection, const TextSelection.collapsed(offset: 42));
      e.editor.execute([
        const ChangeSelectionRequest(
          DocumentSelection.collapsed(
            position: DocumentPosition(nodeId: "img", nodePosition: UpstreamDownstreamNodePosition.downstream()),
          ),
          SelectionChangeType.placeCaret,
          SelectionReason.userInteraction,
        ),
      ]);
      await tester.pump();
      data = _node(tester).getSemanticsData();
      expect(data.textSelection, const TextSelection.collapsed(offset: 52));
      expect(data.value.substring(47, 52), "A cat");

      // Typing changes the value.
      e.select(const _At("last", 4), const _At("last", 4));
      e.editor.execute([
        InsertTextRequest(
          documentPosition: e.composer.selection!.extent,
          textToInsert: " words",
          attributions: const {},
        ),
      ]);
      await tester.pump();
      expect(_node(tester).getSemanticsData().value, endsWith("\nlast words"));

      handle.dispose();
    });

    testWidgets("a screen reader sets the selection and moves the caret", (tester) async {
      final handle = tester.ensureSemantics();
      final e = await _pump(tester);
      _act(tester, SemanticsAction.tap);
      await tester.pump();
      // (The frame after the one that moved focus describes the focused field.)
      await tester.pump();

      // "paragraph" in the second node.
      _act(tester, SemanticsAction.setSelection, {"base": 12, "extent": 21});
      await tester.pump();
      expect(e.composer.selection!.base, const _At("p1", 6).position);
      expect(e.composer.selection!.extent, const _At("p1", 15).position);

      // An offset in a label, or past the end, lands in the nearest content.
      _act(tester, SemanticsAction.setSelection, {"base": 0, "extent": 0});
      await tester.pump();
      expect(e.composer.selection!.extent, const _At("h", 0).position);
      _act(tester, SemanticsAction.setSelection, {"base": 9999, "extent": 9999});
      await tester.pump();
      expect(e.composer.selection!.extent, const _At("last", 4).position);

      _act(tester, SemanticsAction.setSelection, {"base": 6, "extent": 6});
      await tester.pump();
      expect(e.composer.selection!.extent, const _At("p1", 0).position);
      _act(tester, SemanticsAction.moveCursorForwardByCharacter, false);
      await tester.pump();
      expect(e.composer.selection!.extent, const _At("p1", 1).position);
      _act(tester, SemanticsAction.moveCursorForwardByWord, true);
      await tester.pump();
      expect(e.composer.selection!.base, const _At("p1", 1).position);
      expect(e.composer.selection!.extent, const _At("p1", 5).position);
      _act(tester, SemanticsAction.moveCursorBackwardByCharacter, false);
      await tester.pump();
      expect(e.composer.selection!.isCollapsed, isTrue);
      // Across the line break, into the node before.
      _act(tester, SemanticsAction.setSelection, {"base": 6, "extent": 6});
      await tester.pump();
      _act(tester, SemanticsAction.moveCursorBackwardByCharacter, false);
      await tester.pump();
      expect(e.composer.selection!.extent, const _At("h", 5).position);

      handle.dispose();
    });

    testWidgets("offers copy and cut with a selection, and paste, while focused", (tester) async {
      final handle = tester.ensureSemantics();
      final e = await _pump(tester);
      String? clipboard = "pasted ";
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == "Clipboard.setData") {
          clipboard = (call.arguments as Map)["text"] as String?;
        }
        if (call.method == "Clipboard.getData") {
          return {"text": clipboard};
        }
        return null;
      });
      addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));

      expect(_node(tester), isNot(isSemantics(hasPasteAction: true)));
      _act(tester, SemanticsAction.tap);
      await tester.pump();
      await tester.pump();
      e.select(const _At("last", 0), const _At("last", 0));
      await tester.pump();
      expect(_node(tester), isSemantics(hasPasteAction: true, hasSetSelectionAction: true));
      expect(_node(tester), isNot(isSemantics(hasCopyAction: true)));

      _act(tester, SemanticsAction.paste);
      await tester.pump();
      await tester.pump();
      expect((e.document.getNodeById("last")! as TextNode).text.toPlainText(), "pasted last");

      e.select(const _At("last", 0), const _At("last", 6));
      await tester.pump();
      expect(_node(tester), isSemantics(hasCopyAction: true, hasCutAction: true));
      _act(tester, SemanticsAction.cut);
      await tester.pump();
      expect(clipboard, "pasted");
      expect((e.document.getNodeById("last")! as TextNode).text.toPlainText(), " last");

      handle.dispose();
    });

    testWidgets("an empty document is still a text field, with nothing in it", (tester) async {
      final handle = tester.ensureSemantics();
      await _pump(
        tester,
        document: MutableDocument(
          nodes: [ParagraphNode(id: "only", text: AttributedText())],
        ),
      );

      expect(_node(tester), isSemantics(isTextField: true, isMultiline: true, value: ""));

      handle.dispose();
    });

    testWidgets("assembles the text only while a screen reader is in use", (tester) async {
      var labelled = 0;
      final e = await _pump(
        tester,
        labeler: (document, node) {
          labelled++;
          return null;
        },
      );
      e.select(const _At("last", 4), const _At("last", 4));
      e.editor.execute([
        InsertTextRequest(documentPosition: e.composer.selection!.extent, textToInsert: "x", attributions: const {}),
      ]);
      await tester.pump();
      expect(labelled, 0);

      final handle = tester.ensureSemantics();
      await tester.pump();
      expect(labelled, e.document.nodeCount);
      // A caret move alone doesn't assemble it again.
      e.select(const _At("last", 2), const _At("last", 2));
      await tester.pump();
      expect(labelled, e.document.nodeCount);

      handle.dispose();
    }, semanticsEnabled: false);
  });

  group("DocumentSemanticsText", () {
    test("maps every position to an offset and back", () {
      final document = _document();
      final text = DocumentSemanticsText.of(document, labeler: (document, node) => node is ListItemNode ? "• " : null);
      expect(text.text, "Title\nFirst paragraph with bold words.\n• an item\n\n\nlast");

      for (final node in document) {
        if (node is TextNode) {
          for (var o = 0; o <= node.text.length; o++) {
            final position = DocumentPosition(
              nodeId: node.id,
              nodePosition: TextNodePosition(offset: o),
            );
            expect(text.positionAt(text.offsetOf(position)!), position);
          }
        } else {
          final offset = text.offsetOf(DocumentPosition(nodeId: node.id, nodePosition: node.endPosition))!;
          expect(text.positionAt(offset)!.nodeId, node.id);
        }
      }
      // Within the list item's label: the start of its text.
      final item = text.text.indexOf("• ");
      expect(text.positionAt(item), const DocumentPosition(nodeId: "li", nodePosition: TextNodePosition(offset: 0)));
      expect(
        text.positionAt(item + 1),
        const DocumentPosition(nodeId: "li", nodePosition: TextNodePosition(offset: 0)),
      );
      expect(text.offsetOf(const DocumentPosition(nodeId: "gone", nodePosition: TextNodePosition(offset: 0))), isNull);
    });
  });

  group("EditorClipboard", () {
    testWidgets("an app's own copy, cut and paste are used by the editor's operations", (tester) async {
      String? clipboard;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == "Clipboard.setData") {
          clipboard = (call.arguments as Map)["text"] as String?;
        }
        if (call.method == "Clipboard.getData") {
          return {"text": clipboard};
        }
        return null;
      });
      addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
      final appClipboard = _ShoutingClipboard();
      final e = await _pump(tester, clipboard: appClipboard);
      final ops = CommonEditorOperations(
        editor: e.editor,
        document: e.document,
        composer: e.composer,
        documentLayoutResolver: () => e.layoutKey.currentState! as DocumentLayout,
      );

      e.select(const _At("h", 0), const _At("h", 5));
      ops.copy();
      await tester.pump();
      expect(clipboard, "TITLE");

      e.select(const _At("last", 4), const _At("last", 4));
      ops.paste();
      await tester.pump();
      await tester.pump();
      expect(appClipboard.pasted, ["TITLE"]);
      expect((e.document.getNodeById("last")! as TextNode).text.toPlainText(), "last<TITLE>");

      e.select(const _At("last", 0), const _At("last", 4));
      ops.cut();
      await tester.pump();
      expect(clipboard, "LAST");
      expect((e.document.getNodeById("last")! as TextNode).text.toPlainText(), "<TITLE>");
    });
  });
}

class _ShoutingClipboard extends EditorClipboard {
  final pasted = <String>[];

  @override
  String copy(Document document, DocumentSelection selection) {
    final node = document.getNodeById(selection.base.nodeId)! as TextNode;
    final range = selection.normalize(document);
    return node.text
        .toPlainText()
        .substring(
          (range.start.nodePosition as TextNodePosition).offset,
          (range.end.nodePosition as TextNodePosition).offset,
        )
        .toUpperCase();
  }

  @override
  void paste(Editor editor, String text) {
    pasted.add(text);
    editor.execute([
      InsertTextRequest(
        documentPosition: editor.composer.selection!.extent,
        textToInsert: "<$text>",
        attributions: const {},
      ),
    ]);
  }
}

class _At {
  const _At(this.nodeId, this.offset);
  final String nodeId;
  final int offset;
  DocumentPosition get position => DocumentPosition(
    nodeId: nodeId,
    nodePosition: TextNodePosition(offset: offset),
  );
}

class _Editor {
  _Editor(this.document, this.composer, this.editor, this.focus, this.layoutKey);
  final MutableDocument document;
  final MutableDocumentComposer composer;
  final Editor editor;
  final FocusNode focus;
  final GlobalKey layoutKey;

  void select(_At base, _At extent) {
    editor.execute([
      ChangeSelectionRequest(
        DocumentSelection(base: base.position, extent: extent.position),
        SelectionChangeType.placeCaret,
        SelectionReason.userInteraction,
      ),
    ]);
  }
}

MutableDocument _document() {
  return MutableDocument(
    nodes: [
      ParagraphNode(id: "h", text: AttributedText("Title"), metadata: const {"blockType": header1Attribution}),
      ParagraphNode(
        id: "p1",
        text: AttributedText(
          "First paragraph with bold words.",
          AttributedSpans(
            attributions: const [
              SpanMarker(attribution: boldAttribution, offset: 21, markerType: SpanMarkerType.start),
              SpanMarker(attribution: boldAttribution, offset: 24, markerType: SpanMarkerType.end),
            ],
          ),
        ),
      ),
      ListItemNode.unordered(id: "li", text: AttributedText("an item")),
      ImageNode(id: "img", imageUrl: "https://example.com/cat.png", altText: "A cat"),
      HorizontalRuleNode(id: "hr"),
      ParagraphNode(id: "last", text: AttributedText("last")),
    ],
  );
}

Future<_Editor> _pump(
  WidgetTester tester, {
  MutableDocument? document,
  DocumentNodeSemanticsLabeler labeler = defaultDocumentNodeSemanticsLabeler,
  EditorClipboard? clipboard,
}) async {
  final doc = document ?? _document();
  final composer = MutableDocumentComposer();
  final editor = clipboard == null
      ? createDefaultDocumentEditor(document: doc, composer: composer)
      : Editor(
          editables: {Editor.documentKey: doc, Editor.composerKey: composer, EditorClipboard.key: clipboard},
          requestHandlers: List.from(defaultRequestHandlers),
          reactionPipeline: List.from(defaultEditorReactions),
        );
  final focus = FocusNode();
  addTearDown(focus.dispose);
  final layoutKey = GlobalKey();
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SuperEditor(
          editor: editor,
          focusNode: focus,
          documentLayoutKey: layoutKey,
          nodeSemanticsLabeler: labeler,
          componentBuilders: const [_NoImageBuilder(), ...defaultComponentBuilders],
        ),
      ),
    ),
  );
  await tester.pump();
  return _Editor(doc, composer, editor, focus, layoutKey);
}

/// Draws an image node as a box, so the test loads nothing from the network.
class _NoImageBuilder implements ComponentBuilder {
  const _NoImageBuilder();

  @override
  SingleColumnLayoutComponentViewModel? createViewModel(Document document, DocumentNode node) {
    return null;
  }

  @override
  Widget? createComponent(
    SingleColumnDocumentComponentContext componentContext,
    SingleColumnLayoutComponentViewModel componentViewModel,
  ) {
    if (componentViewModel is! ImageComponentViewModel) {
      return null;
    }
    return BoxComponent(key: componentContext.componentKey, child: const SizedBox(height: 40, width: 40));
  }
}

SemanticsNode _node(WidgetTester tester) => tester.getSemantics(find.byType(SuperEditorSemantics));

void _act(WidgetTester tester, SemanticsAction action, [Object? args]) {
  tester.binding.performSemanticsAction(
    SemanticsActionEvent(type: action, nodeId: _node(tester).id, viewId: tester.view.viewId, arguments: args),
  );
}
