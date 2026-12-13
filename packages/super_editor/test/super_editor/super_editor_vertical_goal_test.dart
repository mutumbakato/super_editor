import "package:flutter_test/flutter_test.dart";
import "package:flutter_test_robots/flutter_test_robots.dart";
import "package:super_editor/super_editor.dart";
import "package:super_editor/super_editor_test.dart";

import "../test_runners.dart";

// Up and Down keep the column a run of presses started from: across blocks drawn at different
// indents, and back out of a shorter line.
void main() {
  group("SuperEditor > Up and Down keep the column >", () {
    testAllInputsOnDesktop("across a list item drawn further right", (tester, {required TextInputSource inputSource}) async {
      final context = await tester //
          .createDocument()
          .fromMarkdown("A paragraph of words\n\n- a list item of words\n\nAnother paragraph")
          .withInputSource(inputSource)
          .pump();
      final first = context.document.first.id;
      await tester.placeCaretInParagraph(first, 14);
      final x0 = _caretX(context);

      await tester.pressDownArrow();
      expect(_caretX(context), moreOrLessEquals(x0, epsilon: _half(context)));
      await tester.pressDownArrow();
      expect(_caretX(context), moreOrLessEquals(x0, epsilon: _half(context)));
      await tester.pressUpArrow();
      await tester.pressUpArrow();
      expect((SuperEditorInspector.findDocumentSelection()!.extent.nodePosition as TextNodePosition).offset, 14);
    });

    testAllInputsOnDesktop("back out of a shorter line", (tester, {required TextInputSource inputSource}) async {
      final context = await tester //
          .createDocument()
          .fromMarkdown("A long paragraph of words\n\nShort\n\nAnother long paragraph")
          .withInputSource(inputSource)
          .pump();
      final first = context.document.first.id;
      await tester.placeCaretInParagraph(first, 20);
      final x0 = _caretX(context);

      await tester.pressDownArrow();
      final short = context.document.getNodeAt(1)!;
      final atShort = SuperEditorInspector.findDocumentSelection()!.extent;
      expect(atShort.nodeId, short.id);
      expect((atShort.nodePosition as TextNodePosition).offset, 5);
      await tester.pressDownArrow();
      expect((SuperEditorInspector.findDocumentSelection()!.extent.nodePosition as TextNodePosition).offset, 20);
      expect(_caretX(context), moreOrLessEquals(x0, epsilon: _half(context)));
    });

    testAllInputsOnDesktop("a caret placed another way starts a new column", (tester, {required TextInputSource inputSource}) async {
      final context = await tester //
          .createDocument()
          .fromMarkdown("A long paragraph of words\n\nShort\n\nAnother long paragraph")
          .withInputSource(inputSource)
          .pump();
      await tester.placeCaretInParagraph(context.document.first.id, 20);
      await tester.pressDownArrow();
      await tester.placeCaretInParagraph(context.document.getNodeAt(1)!.id, 2);
      await tester.pressDownArrow();
      expect((SuperEditorInspector.findDocumentSelection()!.extent.nodePosition as TextNodePosition).offset, 2);
    });
  });
}

double _caretX(TestDocumentContext context) {
  final layout = SuperEditorInspector.findDocumentLayout();
  return layout.getRectForPosition(SuperEditorInspector.findDocumentSelection()!.extent)!.left;
}

// Half a glyph: the nearest caret place is never further than that from the column.
double _half(TestDocumentContext context) => 8;
