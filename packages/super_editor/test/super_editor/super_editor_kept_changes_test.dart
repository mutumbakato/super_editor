import 'package:flutter_test/flutter_test.dart';
import 'package:super_editor/super_editor.dart';

// Changes from outside the editor (Editor.executeKept): replayed with the history, never undone
// on their own.
void main() {
  group('Editor kept changes', () {
    late MutableDocument document;
    late Editor editor;

    setUp(() {
      document = MutableDocument(nodes: [
        ParagraphNode(id: '1', text: AttributedText('abc')),
        ParagraphNode(id: '2', text: AttributedText('xyz')),
      ]);
      editor = createDefaultDocumentEditor(document: document, composer: MutableDocumentComposer(), isHistoryEnabled: true);
    });

    String text(String id) => (document.getNodeById(id) as TextNode).text.toPlainText();
    EditRequest type(String id, String words) => InsertTextRequest(
          documentPosition: DocumentPosition(nodeId: id, nodePosition: TextNodePosition(offset: text(id).length)),
          textToInsert: words,
          attributions: {},
        );

    test('undo takes back the editor change and keeps the kept one', () {
      editor.execute([type('1', 'd')]);
      editor.executeKept([type('2', '!')]);
      expect([text('1'), text('2')], ['abcd', 'xyz!']);

      editor.undo();
      expect([text('1'), text('2')], ['abc', 'xyz!']);
      expect(editor.canUndo, isFalse);

      editor.undo();
      expect([text('1'), text('2')], ['abc', 'xyz!']);
    });

    test('typing on either side of a kept change stays two undo steps', () {
      editor.execute([type('1', 'd')]);
      editor.executeKept([type('2', '!')]);
      editor.execute([type('1', 'e')]);

      editor.undo();
      expect([text('1'), text('2')], ['abcd', 'xyz!']);
      editor.undo();
      expect([text('1'), text('2')], ['abc', 'xyz!']);
    });

    test('a kept change clears redo, and a change undone from under one has no redo', () {
      editor.execute([type('1', 'd')]);
      editor.undo();
      expect(editor.future, isNotEmpty);
      editor.executeKept([type('2', '!')]);
      expect(editor.future, isEmpty);

      editor.execute([type('1', 'e')]);
      editor.executeKept([type('2', '?')]);
      editor.undo();
      expect([text('1'), text('2')], ['abc', 'xyz!?']);
      expect(editor.future, isEmpty);
    });

    test('a kept change on its own leaves nothing to undo', () {
      editor.executeKept([type('2', '!')]);
      expect(editor.history, hasLength(1));
      expect(editor.canUndo, isFalse);
      editor.undo();
      expect(text('2'), 'xyz!');
    });
  });
}
