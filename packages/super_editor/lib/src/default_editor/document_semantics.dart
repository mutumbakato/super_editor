import "package:flutter/rendering.dart";
import "package:flutter/widgets.dart";
import "package:super_editor/src/core/document.dart";
import "package:super_editor/src/core/document_composer.dart";
import "package:super_editor/src/core/document_layout.dart";
import "package:super_editor/src/core/document_selection.dart";
import "package:super_editor/src/core/edit_context.dart";
import "package:super_editor/src/default_editor/image.dart";
import "package:super_editor/src/default_editor/selection_upstream_downstream.dart";
import "package:super_editor/src/default_editor/text.dart";

/// Returns what a screen reader should be told about the [node], beyond the node's own
/// text, or `null` for nothing.
///
/// For a [TextNode], the label is read before the node's text, e.g., "1. " for an
/// ordered list item, or "Done: " for a completed task. For any other node, the label is
/// everything that's read for the node, e.g., an image's description.
typedef DocumentNodeSemanticsLabeler = String? Function(Document document, DocumentNode node);

/// The default [DocumentNodeSemanticsLabeler], which describes an image by its alt text.
String? defaultDocumentNodeSemanticsLabeler(Document document, DocumentNode node) {
  if (node is ImageNode && node.altText.isNotEmpty) {
    return node.altText;
  }
  return null;
}

/// The text that a screen reader is given for a [Document], and the place of every
/// node's content within that text.
///
/// Every node is given a line of the [text]: a [TextNode]'s line is its label, if it has
/// one, followed by its plain text. Any other node's line is its label.
class DocumentSemanticsText {
  factory DocumentSemanticsText.of(
    Document document, {
    DocumentNodeSemanticsLabeler labeler = defaultDocumentNodeSemanticsLabeler,
  }) {
    final buffer = StringBuffer();
    final nodeIds = <String>[];
    final lineStarts = <int>[];
    final contentStarts = <int>[];
    final contentEnds = <int>[];
    final indexById = <String, int>{};
    final isText = <bool>[];

    for (final node in document) {
      if (nodeIds.isNotEmpty) {
        buffer.write("\n");
      }
      indexById[node.id] = nodeIds.length;
      nodeIds.add(node.id);
      lineStarts.add(buffer.length);
      final label = labeler(document, node);
      if (label != null) {
        buffer.write(label);
      }
      if (node is TextNode) {
        contentStarts.add(buffer.length);
        buffer.write(node.text.toPlainText());
        isText.add(true);
      } else {
        contentStarts.add(lineStarts.last);
        isText.add(false);
      }
      contentEnds.add(buffer.length);
    }

    return DocumentSemanticsText._(
      buffer.toString(),
      nodeIds,
      lineStarts,
      contentStarts,
      contentEnds,
      isText,
      indexById,
    );
  }

  DocumentSemanticsText._(
    this.text,
    this._nodeIds,
    this._lineStarts,
    this._contentStarts,
    this._contentEnds,
    this._isText,
    this._indexById,
  );

  /// The text of the whole document, as a screen reader is given it.
  final String text;

  final List<String> _nodeIds;
  final List<int> _lineStarts;
  final List<int> _contentStarts;
  final List<int> _contentEnds;
  final List<bool> _isText;
  final Map<String, int> _indexById;

  /// Returns the offset in [text] of the document [position], or `null` if the
  /// [position]'s node isn't in the document.
  int? offsetOf(DocumentPosition position) {
    final index = _indexById[position.nodeId];
    if (index == null) {
      return null;
    }

    final nodePosition = position.nodePosition;
    if (_isText[index] && nodePosition is TextNodePosition) {
      return (_contentStarts[index] + nodePosition.offset).clamp(_contentStarts[index], _contentEnds[index]);
    }
    if (nodePosition is UpstreamDownstreamNodePosition && nodePosition.affinity == TextAffinity.upstream) {
      return _lineStarts[index];
    }
    return _contentEnds[index];
  }

  /// Returns the [selection] as a selection within [text], or an invalid selection if
  /// there is no [selection], or it's outside the document.
  TextSelection selectionOf(DocumentSelection? selection) {
    if (selection == null) {
      return const TextSelection.collapsed(offset: -1);
    }

    final base = offsetOf(selection.base);
    final extent = offsetOf(selection.extent);
    if (base == null || extent == null) {
      return const TextSelection.collapsed(offset: -1);
    }
    return TextSelection(baseOffset: base, extentOffset: extent);
  }

  /// Returns the document position at the [offset] in [text], or `null` for an empty
  /// document.
  ///
  /// An offset within a node's label is a position at the start of the node's content.
  DocumentPosition? positionAt(int offset) {
    if (_nodeIds.isEmpty) {
      return null;
    }

    // Find the last node whose line starts at or before the offset.
    var low = 0;
    var high = _nodeIds.length - 1;
    while (low < high) {
      final middle = (low + high + 1) ~/ 2;
      if (_lineStarts[middle] <= offset) {
        low = middle;
      } else {
        high = middle - 1;
      }
    }

    final index = low;
    if (_isText[index]) {
      return DocumentPosition(
        nodeId: _nodeIds[index],
        nodePosition: TextNodePosition(
          offset: (offset - _contentStarts[index]).clamp(0, _contentEnds[index] - _contentStarts[index]),
        ),
      );
    }
    return DocumentPosition(
      nodeId: _nodeIds[index],
      nodePosition: offset <= _lineStarts[index]
          ? const UpstreamDownstreamNodePosition.upstream()
          : const UpstreamDownstreamNodePosition.downstream(),
    );
  }
}

/// Describes a [SuperEditor]'s document to assistive technologies, such as screen
/// readers, as one multiline text field, in the same way that Flutter describes its own
/// text fields.
///
/// Reports the document's text ([DocumentSemanticsText]), the selection within it, and
/// whether the editor has focus, and provides actions to focus the editor, set its
/// selection, move its caret by character and by word, and copy, cut, and paste.
///
/// While the document has content, the semantics of the [sliver] are excluded, because
/// the content is reported as this text field's value, and would otherwise be reported
/// twice. While the document is empty, the semantics of the [sliver] are kept, so that a
/// hint, if one is displayed, describes the editor.
///
/// The editor's content is a sliver, whether the editor scrolls itself or sits in an
/// ancestor's scrollable, so this widget is a sliver, too.
///
/// The text is only assembled while assistive technologies are in use.
class SuperEditorSemantics extends StatefulWidget {
  const SuperEditorSemantics({
    super.key,
    required this.editContext,
    required this.focusNode,
    this.labeler = defaultDocumentNodeSemanticsLabeler,
    this.isReadOnly = false,
    required this.sliver,
  });

  /// The editor's document, composer, and operations.
  final SuperEditorContext editContext;

  /// The editor's focus node.
  final FocusNode focusNode;

  /// Describes each node beyond its text.
  final DocumentNodeSemanticsLabeler labeler;

  /// Whether the document can be changed. A read-only editor isn't offered cut or paste.
  final bool isReadOnly;

  /// The editor's content, which is a sliver.
  final Widget sliver;

  @override
  State<SuperEditorSemantics> createState() => _SuperEditorSemanticsState();
}

class _SuperEditorSemanticsState extends State<SuperEditorSemantics> {
  /// Notifies the render object that the text, selection, or focus changed.
  final _changes = _SemanticsChangeNotifier();

  /// The document's text, assembled when it's first asked for after a change.
  DocumentSemanticsText? _text;

  late bool _isEmpty;

  Document get _document => widget.editContext.document;
  DocumentComposer get _composer => widget.editContext.composer;

  @override
  void initState() {
    super.initState();
    _isEmpty = _isDocumentEmpty;
    _document.addListener(_onDocumentChange);
    _composer.selectionNotifier.addListener(_onSelectionOrFocusChange);
    widget.focusNode.addListener(_onSelectionOrFocusChange);
    // When assistive technologies are turned on, describe the document's text.
    SemanticsBinding.instance.addSemanticsEnabledListener(_onSelectionOrFocusChange);
  }

  @override
  void didUpdateWidget(SuperEditorSemantics oldWidget) {
    super.didUpdateWidget(oldWidget);

    if (widget.editContext.document != oldWidget.editContext.document) {
      oldWidget.editContext.document.removeListener(_onDocumentChange);
      _document.addListener(_onDocumentChange);
      _onDocumentChange(null);
    }
    if (widget.editContext.composer != oldWidget.editContext.composer) {
      oldWidget.editContext.composer.selectionNotifier.removeListener(_onSelectionOrFocusChange);
      _composer.selectionNotifier.addListener(_onSelectionOrFocusChange);
      _onSelectionOrFocusChange();
    }
    if (widget.focusNode != oldWidget.focusNode) {
      oldWidget.focusNode.removeListener(_onSelectionOrFocusChange);
      widget.focusNode.addListener(_onSelectionOrFocusChange);
      _onSelectionOrFocusChange();
    }
    if (widget.labeler != oldWidget.labeler) {
      _onDocumentChange(null);
    }
  }

  @override
  void dispose() {
    _document.removeListener(_onDocumentChange);
    _composer.selectionNotifier.removeListener(_onSelectionOrFocusChange);
    widget.focusNode.removeListener(_onSelectionOrFocusChange);
    SemanticsBinding.instance.removeSemanticsEnabledListener(_onSelectionOrFocusChange);
    _changes.dispose();
    super.dispose();
  }

  bool get _isDocumentEmpty {
    if (_document.isEmpty) {
      return true;
    }
    final first = _document.first;
    return _document.length == 1 && first is TextNode && first.text.isEmpty;
  }

  void _onDocumentChange(DocumentChangeLog? changeLog) {
    _text = null;
    _changes.notify();

    final isEmpty = _isDocumentEmpty;
    if (isEmpty != _isEmpty && mounted) {
      setState(() {
        _isEmpty = isEmpty;
      });
    }
  }

  void _onSelectionOrFocusChange() {
    _changes.notify();
  }

  DocumentSemanticsText get _currentText => _text ??= DocumentSemanticsText.of(_document, labeler: widget.labeler);

  void _onTap() {
    widget.focusNode.requestFocus();
  }

  void _onSetSelection(TextSelection selection) {
    final text = _currentText;
    final base = text.positionAt(selection.baseOffset);
    final extent = text.positionAt(selection.extentOffset);
    if (base == null || extent == null) {
      return;
    }

    widget.editContext.editor.execute([
      ChangeSelectionRequest(
        DocumentSelection(base: base, extent: extent),
        selection.isCollapsed ? SelectionChangeType.placeCaret : SelectionChangeType.expandSelection,
        SelectionReason.userInteraction,
      ),
      const ClearComposingRegionRequest(),
    ]);
  }

  void _moveCaret({required bool upstream, required bool byWord, required bool extendSelection}) {
    final movementModifier = byWord ? MovementModifier.word : null;
    if (upstream) {
      widget.editContext.commonOps.moveCaretUpstream(expand: extendSelection, movementModifier: movementModifier);
    } else {
      widget.editContext.commonOps.moveCaretDownstream(expand: extendSelection, movementModifier: movementModifier);
    }
  }

  void _onCopy() {
    if (_composer.selection != null) {
      widget.editContext.commonOps.copy();
    }
  }

  void _onCut() {
    if (_composer.selection != null) {
      widget.editContext.commonOps.cut();
    }
  }

  void _onPaste() {
    if (_composer.selection != null) {
      widget.editContext.commonOps.paste();
    }
  }

  @override
  Widget build(BuildContext context) {
    return _EditorSemantics(
      changes: _changes,
      text: () => _currentText.text,
      selection: () => _currentText.selectionOf(_composer.selection),
      hasFocus: () => widget.focusNode.hasFocus,
      isReadOnly: widget.isReadOnly,
      textDirection: Directionality.of(context),
      onTap: _onTap,
      onSetSelection: _onSetSelection,
      onMoveCaret: _moveCaret,
      onCopy: _onCopy,
      onCut: _onCut,
      onPaste: _onPaste,
      excludeContent: !_isEmpty,
      child: widget.sliver,
    );
  }
}

class _SemanticsChangeNotifier extends ChangeNotifier {
  void notify() => notifyListeners();
}

typedef _MoveCaretHandler = void Function({
  required bool upstream,
  required bool byWord,
  required bool extendSelection,
});

/// Reports the semantics of an editor as a text field, including its selection, which
/// the [Semantics] widget can't report.
class _EditorSemantics extends SingleChildRenderObjectWidget {
  const _EditorSemantics({
    required this.changes,
    required this.text,
    required this.selection,
    required this.hasFocus,
    required this.isReadOnly,
    required this.excludeContent,
    required this.textDirection,
    required this.onTap,
    required this.onSetSelection,
    required this.onMoveCaret,
    required this.onCopy,
    required this.onCut,
    required this.onPaste,
    required super.child,
  });

  final Listenable changes;
  final String Function() text;
  final TextSelection Function() selection;
  final bool Function() hasFocus;
  final bool isReadOnly;
  final bool excludeContent;
  final TextDirection textDirection;
  final VoidCallback onTap;
  final SetSelectionHandler onSetSelection;
  final _MoveCaretHandler onMoveCaret;
  final VoidCallback onCopy;
  final VoidCallback onCut;
  final VoidCallback onPaste;

  @override
  _RenderEditorSemantics createRenderObject(BuildContext context) {
    return _RenderEditorSemantics(
      changes: changes,
      text: text,
      selection: selection,
      hasFocus: hasFocus,
      isReadOnly: isReadOnly,
      excludeContent: excludeContent,
      textDirection: textDirection,
      onTap: onTap,
      onSetSelection: onSetSelection,
      onMoveCaret: onMoveCaret,
      onCopy: onCopy,
      onCut: onCut,
      onPaste: onPaste,
    );
  }

  @override
  void updateRenderObject(BuildContext context, _RenderEditorSemantics renderObject) {
    renderObject
      ..changes = changes
      ..text = text
      ..selection = selection
      ..hasFocus = hasFocus
      ..isReadOnly = isReadOnly
      ..excludeContent = excludeContent
      ..textDirection = textDirection
      ..onTap = onTap
      ..onSetSelection = onSetSelection
      ..onMoveCaret = onMoveCaret
      ..onCopy = onCopy
      ..onCut = onCut
      ..onPaste = onPaste;
  }
}

class _RenderEditorSemantics extends RenderProxySliver {
  _RenderEditorSemantics({
    required this._changes,
    required this.text,
    required this.selection,
    required this.hasFocus,
    required this._isReadOnly,
    required this._excludeContent,
    required this._textDirection,
    required this.onTap,
    required this.onSetSelection,
    required this.onMoveCaret,
    required this.onCopy,
    required this.onCut,
    required this.onPaste,
  });

  Listenable get changes => _changes;
  Listenable _changes;
  set changes(Listenable newValue) {
    if (newValue == _changes) {
      return;
    }
    if (attached) {
      _changes.removeListener(markNeedsSemanticsUpdate);
      newValue.addListener(markNeedsSemanticsUpdate);
    }
    _changes = newValue;
    markNeedsSemanticsUpdate();
  }

  bool get isReadOnly => _isReadOnly;
  bool _isReadOnly;
  set isReadOnly(bool newValue) {
    if (newValue == _isReadOnly) {
      return;
    }
    _isReadOnly = newValue;
    markNeedsSemanticsUpdate();
  }

  /// Whether the content's own semantics are left out, because the content is this text
  /// field's value.
  bool get excludeContent => _excludeContent;
  bool _excludeContent;
  set excludeContent(bool newValue) {
    if (newValue == _excludeContent) {
      return;
    }
    _excludeContent = newValue;
    markNeedsSemanticsUpdate();
  }

  @override
  bool hitTest(SliverHitTestResult result, {required double mainAxisPosition, required double crossAxisPosition}) {
    // The editor's content takes taps beyond its own extent, e.g., below a short
    // document, so whether a position is hit is for the content to say.
    return child?.hitTest(result, mainAxisPosition: mainAxisPosition, crossAxisPosition: crossAxisPosition) ?? false;
  }

  @override
  void visitChildrenForSemantics(RenderObjectVisitor visitor) {
    if (_excludeContent) {
      return;
    }
    super.visitChildrenForSemantics(visitor);
  }

  TextDirection get textDirection => _textDirection;
  TextDirection _textDirection;
  set textDirection(TextDirection newValue) {
    if (newValue == _textDirection) {
      return;
    }
    _textDirection = newValue;
    markNeedsSemanticsUpdate();
  }

  // The text, selection, and focus are read when the semantics are described, which
  // only happens while assistive technologies are in use. [changes] reports when any of
  // them changed. The callbacks belong to a single State object.
  String Function() text;
  TextSelection Function() selection;
  bool Function() hasFocus;
  VoidCallback onTap;
  SetSelectionHandler onSetSelection;
  _MoveCaretHandler onMoveCaret;
  VoidCallback onCopy;
  VoidCallback onCut;
  VoidCallback onPaste;

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _changes.addListener(markNeedsSemanticsUpdate);
  }

  @override
  void detach() {
    _changes.removeListener(markNeedsSemanticsUpdate);
    super.detach();
  }

  @override
  void describeSemanticsConfiguration(SemanticsConfiguration config) {
    super.describeSemanticsConfiguration(config);

    // Flutter asks for this once when the editor is attached, whether or not assistive
    // technologies are in use. The document's text is only assembled when they are.
    final isDescribing = owner?.semanticsOwner != null;
    final value = isDescribing ? text() : "";
    final textSelection = isDescribing ? selection() : const TextSelection.collapsed(offset: -1);
    final isFocused = hasFocus();

    config
      ..isSemanticBoundary = true
      // Merge the semantics of the editor's content into this node, so that a hint,
      // which is only displayed while the document is empty, describes this node.
      ..isMergingSemanticsOfDescendants = true
      ..isTextField = true
      ..isFocused = isFocused
      ..isEnabled = true
      ..isReadOnly = _isReadOnly
      ..isMultiline = true
      ..value = value
      ..textDirection = _textDirection
      ..onTap = onTap;

    if (isFocused) {
      config.onSetSelection = onSetSelection;
      if (!_isReadOnly) {
        config.onPaste = onPaste;
      }

      if (textSelection.isValid && !textSelection.isCollapsed) {
        config.onCopy = onCopy;
        if (!_isReadOnly) {
          config.onCut = onCut;
        }
      }
    }

    if (textSelection.isValid) {
      config.textSelection = textSelection;

      if (textSelection.extentOffset > 0) {
        config
          ..onMoveCursorBackwardByCharacter = (bool extendSelection) {
            onMoveCaret(upstream: true, byWord: false, extendSelection: extendSelection);
          }
          ..onMoveCursorBackwardByWord = (bool extendSelection) {
            onMoveCaret(upstream: true, byWord: true, extendSelection: extendSelection);
          };
      }
      if (textSelection.extentOffset < value.length) {
        config
          ..onMoveCursorForwardByCharacter = (bool extendSelection) {
            onMoveCaret(upstream: false, byWord: false, extendSelection: extendSelection);
          }
          ..onMoveCursorForwardByWord = (bool extendSelection) {
            onMoveCaret(upstream: false, byWord: true, extendSelection: extendSelection);
          };
      }
    }
  }
}
