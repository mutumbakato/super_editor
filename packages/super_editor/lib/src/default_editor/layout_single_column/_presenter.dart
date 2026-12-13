import "package:attributed_text/attributed_text.dart";
import "package:flutter/foundation.dart";
import "package:material_ui/material_ui.dart";
import "package:super_editor/src/core/document.dart";
import "package:super_editor/src/core/document_layout.dart";
import "package:super_editor/src/core/styles.dart";
import "package:super_editor/src/default_editor/list_items.dart";
import "package:super_editor/src/infrastructure/_logging.dart";

/// Information that is provided to a [ComponentBuilder] to
/// construct an appropriate [DocumentComponent] widget.
class SingleColumnDocumentComponentContext {
  /// Creates a component context.
  const SingleColumnDocumentComponentContext({
    required this.context,
    required this.componentKey,
  });

  /// The [BuildContext] for the parent of the [DocumentComponent]
  /// that needs to be built.
  final BuildContext context;

  /// A [GlobalKey] that must be assigned to the [DocumentComponent]
  /// widget returned by a [ComponentBuilder].
  ///
  /// The [componentKey] is used by the [DocumentLayout] to query for
  /// node-specific information, like node positions and selections.
  final GlobalKey componentKey;
}

/// Produces [SingleColumnLayoutViewModel]s to be displayed by a
/// [SingleColumnDocumentLayout].
///
/// A [SingleColumnLayoutComponentViewModel] is created for every [DocumentNode]
/// in the given [document], using the [ComponentBuilder]s. These component
/// view models are assembled into a [SingleColumnLayoutViewModel].
///
/// The view model is styled by passing it through a series of "style phases",
/// known as a [pipeline]. The final, styled, [SingleColumnLayoutViewModel] is
/// available via the [viewModel] property.
///
/// When the [document] changes, the entire pipeline is re-run to produce
/// a new [SingleColumnLayoutViewModel]. A node that is the same object as last
/// time keeps its view model (nodes are immutable: a change replaces the node),
/// so a keystroke builds one view model, not one per node. An ordered list
/// item's number counts the list items above it, so a list item is also built
/// again when anything in its run above it changed. [ComponentBuilder]s are
/// expected to build from the node alone, apart from that.
///
/// The output from each phase of the pipeline is cached so that when
/// something other than the document changes, like the user's selection,
/// only some of the pipeline phases are re-run. For this reason, the most
/// volatile phases should be placed at the end of the [pipeline].
class SingleColumnLayoutPresenter {
  SingleColumnLayoutPresenter({
    required this._document,
    required this._componentBuilders,
    required this._pipeline,
  }) {
    _assemblePipeline();
    _viewModel = _createNewViewModel();
    _document.addListener(_onDocumentChange);
  }

  void dispose() {
    _listeners.clear();
    _document.removeListener(_onDocumentChange);
    _disassemblePipeline();
  }

  final Document _document;
  final List<ComponentBuilder> _componentBuilders;
  final List<SingleColumnLayoutStylePhase> _pipeline;
  final List<SingleColumnLayoutViewModel?> _phaseViewModels = [];

  /// Each node's view model as last built, with the node and the node above it then.
  var _built = <String, ({DocumentNode node, DocumentNode? above, SingleColumnLayoutComponentViewModel viewModel})>{};
  var _earliestDirtyPhase = 0;

  bool get isDirty => _earliestDirtyPhase < _pipeline.length;

  late SingleColumnLayoutViewModel _viewModel;
  SingleColumnLayoutViewModel get viewModel => _viewModel;

  final _listeners = <SingleColumnLayoutPresenterChangeListener>{};

  void addChangeListener(SingleColumnLayoutPresenterChangeListener listener) {
    _listeners.add(listener);
  }

  void removeChangeListener(SingleColumnLayoutPresenterChangeListener listener) {
    _listeners.remove(listener);
  }

  void _onDocumentChange(_) {
    editorLayoutLog.info("The document changed. Marking the presenter dirty.");
    final wasDirty = isDirty;

    _earliestDirtyPhase = 0;

    if (!wasDirty) {
      // The presenter just went from clean to dirty. Notify listeners.
      for (final listener in _listeners) {
        listener.onPresenterMarkedDirty();
      }
    }
  }

  void _assemblePipeline() {
    // Add all the phases that were provided by the client.
    for (var i = 0; i < _pipeline.length; i += 1) {
      // Create an empty placeholder for cached view models for this phase.
      _phaseViewModels.add(null);

      // Listen for all dirty phase notifications.
      _pipeline[i].dirtyCallback = () {
        final phaseIndex = i;
        if (phaseIndex < 0) {
          throw Exception("A phase marked itself as dirty, but that phase isn't in the pipeline. Index: $phaseIndex");
        }

        final wasDirty = isDirty;
        if (phaseIndex < _earliestDirtyPhase) {
          _earliestDirtyPhase = phaseIndex;
        }

        editorLayoutLog.info("Presenter phase ($phaseIndex) is dirty.");

        if (!wasDirty) {
          // The presenter just went from clean to dirty. Notify listeners.
          for (final listener in _listeners) {
            listener.onPresenterMarkedDirty();
          }
        }
      };
    }
  }

  void _disassemblePipeline() {
    for (final phase in _pipeline) {
      phase.dispose();
    }
  }

  void updateViewModel() {
    editorLayoutLog.info("Calculating an updated view model for document layout.");
    if (_earliestDirtyPhase == _pipeline.length) {
      editorLayoutLog.fine("The presenter is already up to date");
      return;
    }

    editorLayoutLog.fine("Earliest dirty phase is: $_earliestDirtyPhase. Phase count: ${_pipeline.length}");

    final oldViewModel = _viewModel;
    _viewModel = _createNewViewModel();

    editorLayoutLog.info("Done calculating new document layout view model");

    _notifyListenersOfChanges(
      oldViewModel: oldViewModel,
      newViewModel: _viewModel,
    );
  }

  SingleColumnLayoutViewModel _createNewViewModel() {
    editorLayoutLog.fine("Running layout presenter pipeline");
    // (Re)generate all dirty phases.
    SingleColumnLayoutViewModel? newViewModel = _getCleanCachedViewModel();

    if (newViewModel == null) {
      // The document changed. All view models were invalidated. Create a
      // new base document view model.
      final viewModels = <SingleColumnLayoutComponentViewModel>[];
      final built = <String, ({DocumentNode node, DocumentNode? above, SingleColumnLayoutComponentViewModel viewModel})>{};
      DocumentNode? above;
      // Whether a list item above, in the same run of list items, was built again.
      var runChanged = false;
      for (final node in _document) {
        final last = _built[node.id];
        final listItem = node is ListItemNode;
        final kept = last != null &&
            identical(last.node, node) &&
            (!listItem || (identical(last.above, above) && !runChanged));
        SingleColumnLayoutComponentViewModel? viewModel = kept ? last.viewModel : null;
        if (viewModel == null) {
          for (final builder in _componentBuilders) {
            viewModel = builder.createViewModel(_document, node);
            if (viewModel != null) {
              break;
            }
          }
        }
        if (viewModel == null) {
          throw Exception("Couldn't find styler to create component for document node: ${node.runtimeType}");
        }
        viewModels.add(viewModel);
        built[node.id] = (node: node, above: above, viewModel: viewModel);
        runChanged = listItem && !kept;
        above = node;
      }
      _built = built;

      newViewModel = SingleColumnLayoutViewModel(
        componentViewModels: viewModels,
      );
    }

    // Style the document view model.
    for (int i = _earliestDirtyPhase; i < _pipeline.length; i += 1) {
      editorLayoutLog.fine("Running phase $i: ${_pipeline[i]}");
      newViewModel = _pipeline[i].style(_document, newViewModel!);
      editorLayoutLog.fine("Storing phase $i view model");
      _phaseViewModels[i] = newViewModel;
    }
    // We're all clean.
    _earliestDirtyPhase = _pipeline.length;

    return newViewModel!;
  }

  SingleColumnLayoutViewModel? _getCleanCachedViewModel() {
    return _earliestDirtyPhase > 0 && _earliestDirtyPhase < _phaseViewModels.length
        ? _phaseViewModels[_earliestDirtyPhase - 1]
        : null;
  }

  void _notifyListenersOfChanges({
    required SingleColumnLayoutViewModel oldViewModel,
    required SingleColumnLayoutViewModel newViewModel,
  }) {
    editorLayoutLog.finer("Computing layout view model changes to notify listeners of those changes.");

    final addedComponents = <String>[];
    final movedComponents = <String>[];
    final removedComponents = <String>[];
    final changedComponents = <String>[];

    final nodeIdToComponentMap = <String, SingleColumnLayoutComponentViewModel>{};
    final nodeIdToPreviousOrderMap = <String, int>{};
    // Maps a component's node ID to a change code:
    //  -1 - the component was removed
    //   0 - the component is unchanged
    //   1 - the component changed
    //   2 - the component was moved
    //   3 - the component was added
    final changeMap = <String, int>{};

    // Catalog the components in the previous view model.
    for (var i = 0; i < oldViewModel.componentViewModels.length; i += 1) {
      final oldComponent = oldViewModel.componentViewModels[i];
      final nodeId = oldComponent.nodeId;

      nodeIdToComponentMap[nodeId] = oldComponent;
      nodeIdToPreviousOrderMap[nodeId] = i;

      changeMap[nodeId] = -1;
    }

    // Accumulate all changes that we can find between the old view model and the new one.
    for (var i = 0; i < newViewModel.componentViewModels.length; i += 1) {
      final newComponent = newViewModel.componentViewModels[i];
      final nodeId = newComponent.nodeId;

      // (No log lines in this loop: it runs for every node on every change.)
      final oldComponent = nodeIdToComponentMap[nodeId];
      if (oldComponent == null) {
        // This component is new.
        changeMap[nodeId] = 3;
        continue;
      }

      if (nodeIdToPreviousOrderMap[nodeId] != i) {
        // This component moved somewhere else. Mark this view model as changed.
        changeMap[nodeId] = 2;
        continue;
      }

      if (identical(oldComponent, newComponent) || oldComponent == newComponent) {
        // The component hasn't changed.
        changeMap[nodeId] = 0;
        continue;
      }

      if (oldComponent.runtimeType == newComponent.runtimeType) {
        // The component still exists, but it changed.
        changeMap[nodeId] = 1;
        continue;
      }

      // The component has changed type, e.g., from an Image to a
      // Paragraph. This can happen as a result of deletions. Treat
      // this as a component removal.
      changeMap[nodeId] = -1;
    }

    // Convert the change map to lists of changes.
    for (final entry in changeMap.entries) {
      switch (entry.value) {
        case -1:
          removedComponents.add(entry.key);
        case 0:
          // Component was unchanged. Do nothing.
          break;
        case 1:
          changedComponents.add(entry.key);
        case 2:
          movedComponents.add(entry.key);
        case 3:
          addedComponents.add(entry.key);
        default:
          if (kDebugMode) {
            throw Exception("Unknown component change value: ${entry.value}");
          }
      }
    }

    if (addedComponents.isEmpty && movedComponents.isEmpty && changedComponents.isEmpty && removedComponents.isEmpty) {
      // No changes to report.
      editorLayoutLog.fine("Nothing has changed in the view model. Not notifying any listeners.");
      return;
    }

    editorLayoutLog
      ..fine("Notifying layout presenter listeners of changes:")
      ..fine(" - added: $addedComponents")
      ..fine(" - added: $movedComponents")
      ..fine(" - changed: $changedComponents")
      ..fine(" - removed: $removedComponents");
    for (final listener in _listeners.toList()) {
      listener.onViewModelChange(
        addedComponents: addedComponents,
        movedComponents: movedComponents,
        changedComponents: changedComponents,
        removedComponents: removedComponents,
      );
    }
  }
}

class SingleColumnLayoutPresenterChangeListener {
  const SingleColumnLayoutPresenterChangeListener({
    this._onPresenterMarkedDirty,
    this._onViewModelChange,
  });

  final VoidCallback? _onPresenterMarkedDirty;
  final ViewModelChangeCallback? _onViewModelChange;

  void onPresenterMarkedDirty() {
    _onPresenterMarkedDirty?.call();
  }

  void onViewModelChange({
    required List<String> addedComponents,
    required List<String> movedComponents,
    required List<String> changedComponents,
    required List<String> removedComponents,
  }) {
    _onViewModelChange?.call(
      addedComponents: addedComponents,
      movedComponents: movedComponents,
      changedComponents: changedComponents,
      removedComponents: removedComponents,
    );
  }
}

typedef ViewModelChangeCallback = void Function({
  required List<String> addedComponents,
  required List<String> movedComponents,
  required List<String> changedComponents,
  required List<String> removedComponents,
});

/// Creates view models and components to display various [DocumentNode]s
/// in a [Document].
abstract class ComponentBuilder {
  /// Produces a [SingleColumnLayoutComponentViewModel] with default styles for the given
  /// [node], or returns `null` if this builder doesn't apply to the given node.
  SingleColumnLayoutComponentViewModel? createViewModel(Document document, DocumentNode node);

  /// Creates a visual component that renders the given [viewModel],
  /// or returns `null` if this builder doesn't apply to the given [viewModel].
  ///
  /// Returned widgets should be [StatefulWidget]s that mix in [DocumentComponent].
  ///
  /// This method might be invoked with a type of [viewModel] that it
  /// doesn't know how to work with. When this happens, the method should
  /// return `null`, indicating that it doesn't know how to build a component
  /// for the given [viewModel].
  ///
  /// See [ComponentContext] for expectations about how to use the context
  /// to build a component widget.
  Widget? createComponent(
      SingleColumnDocumentComponentContext componentContext, SingleColumnLayoutComponentViewModel componentViewModel);
}

/// A single phase of style rules, which are applied in a pipeline to
/// a baseline [SingleColumnLayoutViewModel].
///
/// Each such phase takes an incoming layout view model, copies it,
/// makes any desired style changes, and then returns the new view model.
///
/// Example:
///
/// (baseline) --> (text styles) --> (selection styles) --> (layout)
abstract class SingleColumnLayoutStylePhase {
  void dispose() {
    _dirtyCallback = null;
  }

  VoidCallback? _dirtyCallback;
  set dirtyCallback(VoidCallback? newCallback) => _dirtyCallback = newCallback;

  /// Marks this phase as needing to re-run its view model calculations.
  @protected
  void markDirty() {
    editorLayoutLog.info("Marking a layout phase as dirty: $runtimeType");
    _dirtyCallback?.call();
  }

  /// Styles a [SingleColumnLayoutViewModel] by adjusting the given viewModel.
  SingleColumnLayoutViewModel style(Document document, SingleColumnLayoutViewModel viewModel);
}

/// What a style phase styled each component into last time, so that a phase re-run
/// for one changed node gives every other node back its last output (the same object,
/// which the presenter and the layout then see as unchanged).
///
/// A component is styled again when its incoming view model isn't the same object
/// as last time, or when its [key] differs: [DocumentNode]s in the key compare by
/// identity, everything else by `==`. Call [clear] when something the phase styles
/// from, outside the key, changes (its stylesheet, its colors).
class ComponentStyleMemo {
  var _last = <String, ({SingleColumnLayoutComponentViewModel input, List<Object?> key, SingleColumnLayoutComponentViewModel output})>{};
  var _now = <String, ({SingleColumnLayoutComponentViewModel input, List<Object?> key, SingleColumnLayoutComponentViewModel output})>{};

  /// Starts a pass over all components.
  void begin() {
    _now = {};
  }

  /// [input] styled by [restyle], or last time's output when nothing it's styled from changed.
  SingleColumnLayoutComponentViewModel style(
    SingleColumnLayoutComponentViewModel input,
    List<Object?> key,
    SingleColumnLayoutComponentViewModel Function() restyle,
  ) {
    final last = _last[input.nodeId];
    final output = last != null && identical(last.input, input) && _sameKey(last.key, key) ? last.output : restyle();
    _now[input.nodeId] = (input: input, key: key, output: output);
    return output;
  }

  /// Ends the pass: what wasn't styled in it is forgotten.
  void end() {
    _last = _now;
  }

  /// Forgets every output, so the next pass styles every component.
  void clear() {
    _last = {};
  }

  static bool _sameKey(List<Object?> a, List<Object?> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i += 1) {
      final x = a[i], y = b[i];
      if (identical(x, y)) continue;
      if (x is DocumentNode || y is DocumentNode || x != y) return false;
    }
    return true;
  }
}

/// [AttributionStyleBuilder] that returns a default `TextStyle`, for
/// use when creating baseline view models before the text styles are
/// configured.
TextStyle noStyleBuilder(Set<Attribution> attributions) {
  return const TextStyle(
    // Even though this a "no style" builder, we supply a font size
    // and line height because there are a number of places in the editor
    // where these details are needed for layout calculations.
    fontSize: 16,
    height: 1.0,
  );
}

/// View model for an entire [SingleColumnDocumentLayout].
class SingleColumnLayoutViewModel {
  SingleColumnLayoutViewModel({
    this.padding = EdgeInsets.zero,
    required this._componentViewModels,
  })  : _viewModelsByNodeId = {} {
    for (final componentViewModel in _componentViewModels) {
      _viewModelsByNodeId[componentViewModel.nodeId] = componentViewModel;
    }
  }

  final EdgeInsetsGeometry padding;

  final List<SingleColumnLayoutComponentViewModel> _componentViewModels;
  List<SingleColumnLayoutComponentViewModel> get componentViewModels => _componentViewModels;

  final Map<String, SingleColumnLayoutComponentViewModel> _viewModelsByNodeId;
  SingleColumnLayoutComponentViewModel? getComponentViewModelByNodeId(String nodeId) => _viewModelsByNodeId[nodeId];
}

/// Base class for a component view model that appears within a
/// [SingleColumnDocumentLayout].
abstract class SingleColumnLayoutComponentViewModel {
  SingleColumnLayoutComponentViewModel({
    required this.nodeId,
    required this.createdAt,
    this.maxWidth,
    required this.padding,
    this.opacity = 1.0,
  });

  final String nodeId;

  /// When view model's corresponding node was created, which can be used for
  /// making decisions about animated invalidations.
  ///
  /// Reporting the creation time is optional. Stylers must handle cases where
  /// no creation timestamp is available.
  DateTime? createdAt;

  /// The maximum width of this component in the layout, or `null` to
  /// defer to the layout's preference.
  double? maxWidth;

  /// The padding applied around this component.
  EdgeInsetsGeometry padding;

  /// The opacity of this whole node.
  double opacity;

  void applyStyles(Map<String, dynamic> styles) {
    maxWidth = (styles[Styles.maxWidth] ?? double.infinity) as double?;
    padding = (styles[Styles.padding] as CascadingPadding?)?.toEdgeInsets() ?? EdgeInsets.zero;
    opacity = (styles[Styles.opacity] ?? 1.0) as double;
  }

  SingleColumnLayoutComponentViewModel copy();

  @override
  // ignore: avoid_equals_and_hash_code_on_mutable_classes
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is SingleColumnLayoutComponentViewModel &&
          runtimeType == other.runtimeType &&
          nodeId == other.nodeId &&
          createdAt == other.createdAt &&
          maxWidth == other.maxWidth &&
          padding == other.padding &&
          opacity == other.opacity;

  @override
  // ignore: avoid_equals_and_hash_code_on_mutable_classes
  int get hashCode => nodeId.hashCode ^ createdAt.hashCode ^ maxWidth.hashCode ^ padding.hashCode ^ opacity.hashCode;
}
