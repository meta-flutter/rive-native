/// The wasm scripting backend as the editor drives it: a VM booted from a
/// baked module, and hosts that run a stage scripted object on it through the
/// runtime's own ScriptBackend seam. Only available when the native library
/// was built with `--scripting_vm=wasm` or `both`; see [riveScriptingWasm].
library;

import 'dart:typed_data';

import 'package:flutter/foundation.dart' show ChangeNotifier;
import 'package:rive_native/rive_luau.dart' show ConsoleEntry;
import 'package:rive_native/rive_native.dart';

import 'src/ffi/rive_wasm_ffi.dart'
    if (dart.library.js_interop) 'src/web/rive_wasm_web.dart';

export 'src/scripting_flavor.dart';

/// Whether the loaded native library carries the wasm scripting backend.
bool get wasmScriptingAvailable =>
    riveScriptingWasm && wasmScriptingAvailableNative;

/// What a booted module executes on: the interpreter, native code wamrc
/// compiled ahead of time at -O0 or -O3, or the browser's own engine.
enum WasmExecutionTier { interp, aotO0, aotO3, browser }

/// Points the AOT compiler at [wamrcPath] and the directory its artifacts
/// persist in. An empty [wamrcPath] falls back to RIVE_WAMRC.
void configureWasmAotCompiler({
  required String wamrcPath,
  required String cacheDir,
}) => configureWasmAotNative(wamrcPath, cacheDir);

/// Outcome of [WasmScriptingVM.boot]: a VM, or the boot error.
class WasmVMBoot {
  final WasmScriptingVM? vm;
  final String error;
  WasmVMBoot({this.vm, this.error = ''});
}

abstract class WasmScriptingVM {
  /// Boots [module] on the wasm engine. The module's top level, including
  /// every riveRegister call, runs here; its prints land in the console.
  static WasmVMBoot boot(Uint8List module, Factory riveFactory) =>
      bootWasmScriptingVM(module, riveFactory);

  /// The execution budget VMs booted after this call start with, so a
  /// module's top level gets the one its hooks get. 0 runs them unbounded.
  static void setDefaultExecutionTimeout(int timeoutMs) =>
      setDefaultWasmExecutionTimeoutNative(timeoutMs);

  /// While [on], modules start only with fuel, the one bound a host can count
  /// on, and others fail to start.
  static void requireBounds(bool on) => requireWasmBoundsNative(on);

  bool get isDisposed;

  /// The console fills from module prints and host call failures.
  final consoleHasData = ChangeNotifier();
  bool readConsole(List<ConsoleEntry> entries);
  void writeConsole(ConsoleEntry entry);

  String get lastError;

  WasmExecutionTier get executionTier;

  /// Device pixels per layout point, re-announced to every layout script.
  void displayScale(double scale);

  void setExecutionTimeout(int timeoutMs);

  /// Answers the module's reads of a scripted object's buffer inputs
  /// (rive_editor_v1 input_bytes) from [provider]: the bytes of the input at
  /// `path` of the object the editor names by `objectId`, or null for none.
  /// Null stops answering. It's called during the module call that asks, on
  /// this thread, so it must only look the bytes up: never call into this
  /// VM. A native library built before this answers nothing.
  void serveInputBytes(
    Uint8List? Function(String objectId, String path)? provider,
  );

  /// Whether the VM's fetch() reaches the network; on by default. Off, a
  /// fetch() rejects with "disabled", and one in flight is aborted. A
  /// native library built before this answers nothing and leaves it on.
  void allowFetch(bool allowed);

  /// Hands the VM a shader the workspace compiled for this bake, since the
  /// file it booted onto carries no compiled WGSL of its own.
  void registerShaderRstb(String name, Uint8List bytes);

  /// Whether [registerShaderRstb] gave the VM a shader of that name.
  bool hasShaderRstb(String name);

  /// Runs a script's `export()` in an edit time module: [request] names the
  /// script class and carries the object's inputs (host_script_export in
  /// rive/editor). Null when the module has no such class or the call
  /// failed; else what export() wrote.
  Uint8List? runExport(Uint8List request) {
    final result = runScriptHook(ScriptHook.export, request);
    return result.status < 0 ? null : result.bytes;
  }

  /// Runs an edit time hook of a script in an edit time module on
  /// [request], laid out as rive/editor's host_script_export,
  /// host_script_problems or host_script_pick takes it.
  ScriptHookResult runScriptHook(ScriptHook hook, Uint8List request);
  void setPlaying(bool playing);

  void dispose();
}

/// Something a script's `pick()` reported near the pointer, for a tool:
/// its object's id as [EditorObject.id] has it, the kind and part the script
/// gave it, and its distance from the pointer in world units.
class EditorHit {
  final String id;
  final int kind;
  final int part;
  final double distance;

  const EditorHit(this.id, this.kind, this.part, this.distance);

  @override
  String toString() => 'EditorHit($id, $kind, $part, $distance)';
}

/// The edit time hooks [WasmScriptingVM.runScriptHook] runs.
enum ScriptHook { export, problems, pick, gizmo }

/// What [WasmScriptingVM.runScriptHook] answers: [status] is what the hook
/// returned, and [bytes] what it wrote when that is not negative. -1 means
/// no class has the request's name, -2 that pick() has no instance for the
/// request's key ([hookTrapped] and [hookMissing] are the others).
typedef ScriptHookResult = ({int status, Uint8List bytes});

/// The hook trapped, or ran past its call budget.
const hookTrapped = -3;

/// The module has no such hook: an edit time bake without hooks, or a web
/// build, which runs no edit time module.
const hookMissing = -4;

/// Delivers async work for every VM on this thread. The editor polls with this
/// only where Luau is not linked.
void pollWasmAsyncWork() => pollWasmAsyncWorkNative();

/// Whether [pollWasmAsyncWork] still has work to deliver on this thread:
/// fetches and decodes, and the wasm VMs' held outcomes, lanes, main waits and
/// streams. False with a library built before it.
bool hasPendingWasmAsyncWork() => hasPendingWasmAsyncWorkNative();

enum ScriptDataKind { none, number, string, boolean, color }

class ScriptDataResult {
  final ScriptDataKind kind;
  final double number;
  final String string;
  final bool boolean;
  final int color;
  const ScriptDataResult({
    this.kind = ScriptDataKind.none,
    this.number = 0,
    this.string = '',
    this.boolean = false,
    this.color = 0,
  });
}

/// The paint snapshot a path effect script reads from its node argument.
class PathEffectPaint {
  final bool isStroke;
  final int cap;
  final int join;
  final int blendMode;
  final int color;
  final double thickness;
  final double feather;
  const PathEffectPaint({
    required this.isStroke,
    this.cap = 0,
    this.join = 0,
    this.blendMode = 0,
    this.color = 0xFF000000,
    this.thickness = 1,
    this.feather = 0,
  });
}

/// The nodes a script reaches on a stage whose shapes live in Dart: a path
/// effect's shape, or the artboard a scripted object lives in, and the nodes
/// reached from them. Ids are the source's own, 0 is none. A path effect's
/// need only hold for the [ScriptedHost.pathEffect] call that lent the shape;
/// [ScriptedHost.setStageNodes] lends a source for as long as the host.
abstract class WasmNodeSource {
  /// Set on the ids of [nodeRefs], which a [ScriptedHost.setNodeRefInput]
  /// pushes; the ids any other source hands out leave it clear.
  static const int nodeRefBit = 0x80000000;

  /// The stage's nodes that NodeRef inputs name, by ids carrying
  /// [nodeRefBit]. A script reads them on any call into it, and writes them
  /// only from advance.
  static set nodeRefs(WasmNodeSource? source) => setWasmNodeRefSource(source);

  /// The runtime's ArtboardWire node fields [set] receives.
  static const int fieldX = 0;
  static const int fieldY = 1;
  static const int fieldRotation = 2;
  static const int fieldScaleX = 3;
  static const int fieldScaleY = 4;
  static const int fieldPosition = 5;
  static const int fieldScale = 6;

  /// Writes x, y, rotation, scaleX, scaleY.
  void transform(int node, Float32List out);
  void set(int node, int field, double v0, double v1);
  void worldTransform(int node, Float32List out);
  void setWorldTransform(int node, Float32List values);

  /// Sets the local transform that puts the node at [world].
  void decompose(int node, Float32List world);

  /// Null when the node is not a path.
  RenderPath? path(int node);

  /// 0 when the parent is not a node.
  int parent(int node);

  /// The children that are nodes, in order.
  List<int> children(int node);

  /// The node the NodeRef id [ref] names right now, 0 for none: its target
  /// can be deleted or stop being one it accepts after the id was handed out.
  int resolveRef(int ref) => ref;

  /// The name a runtime would read, empty when it was not exported.
  String name(int node);

  /// The node of that exported name in the node's artboard, 0 when none.
  int find(int node, String name);

  /// Writes width, height, minX, minY, maxX, maxY of the node's artboard.
  void artboardMetrics(int node, Float32List out);

  /// Writes minX, minY, maxX, maxY of the node's own box in its local space
  /// (a runtime's localBounds), zero for a node with no size of its own. A
  /// source that can't measure its nodes writes zero for all of them.
  void bounds(int node, Float32List out) => out.fillRange(0, 4, 0);
}

/// A gamepad invocation as the editor's stage sees it.
class GamepadWire {
  /// 0 connected, 1 event, 2 disconnected.
  final int kind;
  final int deviceId;
  final int buttonMask;
  final List<double> buttonValues;
  final List<double> axes;
  final int mapping;

  /// 0 button, 1 axis.
  final int changeKind;
  final int changeIndex;
  final double changeValue;
  const GamepadWire({
    required this.kind,
    required this.deviceId,
    this.buttonMask = 0,
    this.buttonValues = const [],
    this.axes = const [],
    this.mapping = 0,
    this.changeKind = 0,
    this.changeIndex = 0,
    this.changeValue = 0,
  });
}

/// One stage scripted object running on a file's wasm VM. The Dart core
/// object owns it and forwards every protocol call.
abstract class ScriptedHost {
  /// [protocol] is the runtime's ScriptProtocol index.
  static ScriptedHost? make(File file, int protocol) =>
      makeScriptedHost(file, protocol);

  /// Frees the native host; disposes the script first.
  void dispose();

  void setDataContext(InternalDataContext? dataContext);
  void setImplementedMethods(int bits);

  /// Runs the generator registered for [moduleName] in the file.
  bool instantiate(String moduleName);

  /// Calls init once the inputs are set; false tears the instance down.
  bool userInit();
  bool get isActive;

  /// True once since the last call when the script asked for an update.
  bool takeNeedsUpdate();
  bool takeDisplayScaleChanged();

  bool advance(double elapsedSeconds);
  void update();
  void trigger(String name);
  void setNumberInput(String name, double value);
  void setIntegerInput(String name, int value);
  void setBooleanInput(String name, bool value);
  void setStringInput(String name, String value);

  /// A buffer input's bytes (ScriptInputBytes).
  void setBytesInput(String name, Uint8List bytes);

  /// A Vector input's components (ScriptInputVector).
  void setVectorInput(String name, double x, double y, double z);
  void setViewModelInput(String name, InternalViewModelInstanceValue value);
  void setArtboardInput(String name, Artboard artboard);

  /// [id] is a [WasmNodeSource.nodeRefs] id, 0 for none.
  void setNodeRefInput(String name, int id);

  void draw(Renderer renderer);

  /// Null when the script does not implement [method].
  HitResult? pointerEvent(
    String method,
    int pointerId,
    Vec2D localPosition, {
    required int hitType,
    required double timeStamp,
  });
  bool keyboardEvent(int key, int modifiers, bool isPressed, bool isRepeat);
  bool textEvent(String text);
  bool gamepadEvent(String method, GamepadWire gamepad);

  /// The hit() the script gave the pointer event it received.
  HitResult listenerPointer(
    int pointerId,
    Vec2D position,
    Vec2D previousPosition,
    int hitType,
    double timeStamp,
  );

  /// The hit() the script gave the keyboard event it received.
  HitResult listenerKeyboard(
    int key,
    int modifiers,
    bool isPressed,
    bool isRepeat,
  );

  /// The hit() the script gave the text event it received.
  HitResult listenerTextInput(String text);
  void listenerFocus(bool isFocus);
  void listenerReportedEvent(double delaySeconds);
  void listenerViewModelChange();
  void listenerNone();
  void listenerGamepad(GamepadWire gamepad);

  ScriptDataResult dataConvert(
    String method,
    ScriptDataKind kind, {
    double number = 0,
    String text = '',
    bool boolean = false,
    int color = 0,
  });

  /// Lends the script the artboard its object lives in, for
  /// `context:artboard()` and `context:node()`: [artboard] and [self] are
  /// their ids in [nodes], 0 for none, and [factory] reads their paths. Holds
  /// until replaced or the host is disposed; null lends none.
  void setStageNodes(
    Factory factory,
    WasmNodeSource? nodes, {
    int artboard = 0,
    int self = 0,
  });

  /// Null when the script did not run; the caller keeps the source path.
  /// The script's node is [shape] in [nodes], none without them.
  RenderPath? pathEffect(
    Factory factory,
    RenderPath source,
    PathEffectPaint paint, {
    WasmNodeSource? nodes,
    int shape = 0,
  });

  /// Null when the script does not implement [name].
  double? numberMethod(String name, List<double> args);
  bool booleanMethod(String name);

  void layoutResize(double width, double height);

  /// Null when the script does not implement measure.
  Vec2D? layoutMeasure();
}

/// One problem of a format view's document, as the editor's checker reports
/// it. Lines and columns count from 0; an end column of 0 on the end line
/// means the whole line.
class FormatViewProblem {
  final int beginLine;
  final int beginColumn;
  final int endLine;
  final int endColumn;
  final bool warning;
  final String message;
  const FormatViewProblem({
    required this.beginLine,
    required this.beginColumn,
    required this.endLine,
    required this.endColumn,
    required this.message,
    this.warning = false,
  });
}

/// An edit a format view committed, as its document's whole new text.
/// [valid] is false when an operation no longer fit the text; either way the
/// editor answers with [EditorView.editDone].
class FormatViewEdit {
  final String label;
  final String text;
  final bool valid;
  const FormatViewEdit(this.label, this.text, this.valid);
}

/// What the views of an edit-time module (rive/editor) share: the VM booted
/// from the module, and the files they run against. An editor keeps one per
/// module and opens every view of it here (a subject's `make`, such as
/// [FormatView.make]), so a view costs a script object, not a VM boot. [make]
/// adopts the VM, so dispose this and not the VM (the VM's console stays
/// readable through the VM object until it is disposed). Disposing drops the
/// editor's hold; the VM lives on until its last view is disposed too.
///
/// Two files serve its views: [setFile] is the module's own (its build: the
/// declared artboards, view models and assets), [setHostFile] the file being
/// edited, which asset lookups fall back to and named artboard requests
/// resolve in first. Either may change while views are open.
/// The rive/editor version this build hosts: a plugin needs to have been built
/// for [editorApiMinimum] to [editorApiVersion].
int get editorApiVersion => editorApiVersionNative;
int get editorApiMinimum => editorApiMinimumNative;

abstract class EditorModule {
  /// Null where the native library has no editor views (the browser, for
  /// now).
  static EditorModule? make(WasmScriptingVM vm) => makeEditorModuleNative(vm);

  void dispose();
  bool get isDisposed;

  void setFile(File? file);
  void setHostFile(File? file);
}

/// One view an edit-time module (rive/editor) made for an editor surface,
/// driven natively by rive::EditorViewHost: the same driver the CLI editor
/// uses. It runs on its [EditorModule]'s VM, beside the module's other views.
///
/// What it is about belongs to the subject that made it, which opens it and
/// reads its edits: [FormatView] is the subject of one document of a
/// FileFormat. Everything here works the same whatever the subject.
abstract class EditorView {
  void dispose();

  /// The surfaces this editor can show views on ('pane', 'inspector'), for
  /// the view the subject opens next: a module splits what it shows across
  /// them. A host that never says offers the pane alone.
  void setSurfaces(List<String> surfaces);

  bool get hasView;

  /// Why there is no view; empty with one.
  String get status;

  void resize(double width, double height);

  /// The view's content size for a viewport of [width] by [height]; a zero
  /// side is the view fitting the viewport on that axis.
  ({double width, double height}) measure(double width, double height);

  /// Whether the view wants more frames.
  bool advance(double seconds);
  void draw(Renderer renderer);

  /// [kind] is a ListenerType value: 1 exit, 2 down, 3 up, 4 move.
  /// [button] is a W3C button number, [modifiers] the script's modifier bits
  /// (shift 1, control 2, alt 4, meta 8).
  bool pointer(
    int kind,
    int pointerId,
    double x,
    double y, {
    int button = 0,
    int modifiers = 0,
  });
  void scroll(int pointerId, double x, double y, double dx, double dy);

  /// Whether a press at [x], [y] is the view's; one that isn't goes to what
  /// is under the view.
  bool hitTest(double x, double y);
  bool key(int key, int modifiers, {required bool isPressed, bool isRepeat});
  void text(String text);

  /// The editor applied (or dropped) the edit the subject last took.
  void editDone(bool applied);

  /// The edit the subject last took landed and made the object that stood
  /// in it as [editId] ("+0"), whose id is [id]: what the view's ObjectEdit
  /// returned for it takes [id]. Before [editDone], once per object made.
  void editCreated(String editId, String id);

  /// Once a frame: answers the artboards the view asked for by name.
  void tick();
  bool takeRedraw();
  String takeUrl();

  /// Text the view asked to copy since the last call, or null.
  String? takeCopy();

  /// The ids of the objects the view asked to select since the last call
  /// (EditorContext.select), or null when it asked for none.
  List<String>? takeSelect();

  /// Whether the view asked for the clipboard's text since the last call;
  /// answer with [pasted].
  bool takePasteRequest();

  /// The cursor the view asked for since the last call, or null.
  String? takeCursor();

  /// The clipboard's text, answering a paste request.
  void pasted(String text);

  /// The fields of an inspector section: a view opened on the 'fields'
  /// surface is a section, which the host draws as rows of the design
  /// system's controls. Lists them again (index into this list below); empty
  /// for a view that is no section.
  List<EditorField> fields();

  /// How many times the section's fields changed; list them again when it
  /// moves.
  int get fieldsVersion;

  /// A field's value as a number (a bool 0 or 1, an enum its option's
  /// index, a colour its 0xAARRGGBB bits), or as text for a 'string'.
  double fieldValue(int index);
  String fieldText(int index);
  void setField(int index, double value);
  void setFieldText(int index, String text);

  /// Brackets a gesture on a field (a slider's drag): the section commits
  /// or drops the values it took in between.
  void fieldGesture(int index, EditorFieldGesture phase);
}

/// A view of one document of an AnimaScript FileFormat, driven natively by
/// rive::FormatViewHost.
abstract class FormatView extends EditorView {
  /// Null when the module is disposed.
  static FormatView? make(EditorModule module) => makeFormatViewNative(module);

  /// Makes the view of the format registered under [formatScriptId] for the
  /// document at [relPath]. False with [status] set when there is no view.
  bool open({
    required String formatScriptId,
    required String relPath,
    required bool isText,
    required Uint8List bytes,
    List<String> artboards = const [],
    String surface = 'pane',
  });

  void setDocument(Uint8List bytes);
  void setProblems(List<FormatViewProblem> problems);

  /// The first edit the view committed and has not heard back about.
  FormatViewEdit? takeEdit();
}

/// One key of an [EditorObject] on the open timeline. [value] crosses as a
/// property's number does; [interpolation] is empty for a key without one.
class EditorKey {
  final String property;
  final int frame;
  final double value;
  final String interpolation;
  const EditorKey(this.property, this.frame, this.value, this.interpolation);
}

/// The artboard being edited; [bounds] are left, top, right and bottom in its
/// own space.
class EditorArtboard {
  final String id;
  final String name;
  final List<double> bounds;
  const EditorArtboard(this.id, this.name, this.bounds);
}

/// The timeline open in the editor, in frames.
class EditorTimeline {
  final String name;
  final double fps;
  final int duration;
  final double frame;
  const EditorTimeline(this.name, this.fps, this.duration, this.frame);
}

/// One object an inspector's section inspects: the editor's id for it, its
/// type's schema name and its properties by schema name. Everything but a
/// string crosses as a number.
class EditorObject {
  final String id;
  final String type;
  final Map<String, double> numbers;
  final Map<String, String> texts;

  /// The id of its parent, empty for none.
  final String parent;

  /// Its keys on the open timeline, for a host that says.
  final List<EditorKey> keys;

  /// Left, top, right and bottom in the artboard's space, for a host that
  /// says.
  final List<double>? bounds;

  /// The script that runs it, as `require` names it, empty for none.
  final String script;

  /// The inputs that script declares, by name: numbers (a boolean as 0 or 1,
  /// a color as its bits) and strings.
  final Map<String, double> inputs;
  final Map<String, String> inputTexts;

  /// The view model path each bound property reads, by the property's name,
  /// as a formula names one ("Player/health").
  final Map<String, String> binds;

  /// The keys and bindings of the script's input and record fields, each by
  /// the field's path ("points.2.x") where a property's has its name.
  final List<EditorKey> inputKeys;
  final Map<String, String> inputBinds;
  const EditorObject({
    required this.id,
    required this.type,
    this.numbers = const {},
    this.texts = const {},
    this.parent = '',
    this.keys = const [],
    this.bounds,
    this.script = '',
    this.inputs = const {},
    this.inputTexts = const {},
    this.binds = const {},
    this.inputKeys = const [],
    this.inputBinds = const {},
  });
}

/// What an [EditorObjectChange] does, in rive::ObjectViewHost::ChangeKind's
/// order.
enum EditorObjectChangeKind {
  property,
  move,
  create,
  remove,
  reparent,
  moveTo,
  key,
  unkey,
  createScripted,
  input,
  bind,
  unbind,

  /// A buffer input: [property] the input's name, [text] the bytes as
  /// base64.
  inputBytes,

  /// A change to the object's @data records: [property] the path of a list
  /// or a nullable record, [text] "length N", "insert I", "remove I",
  /// "make" or "clear".
  record,

  /// key, unkey, bind and unbind of a field of the object's script:
  /// [property] the field's path ("points.2.x"), [text] as theirs.
  inputKey,
  inputUnkey,
  inputBind,
  inputUnbind,

  /// A copy of the object [property] names and what is under it, put under
  /// the parent [text], which [objectId] stands for as a create's.
  copy,
}

/// One change of an [ObjectViewEdit], by [kind]: a property, whose [text] is
/// null for a number; a move by [x] and [y] in the artboard's space, which the
/// editor applies however the object is positioned, or a moveTo that puts its
/// origin at them; a create of the type
/// [property] under the parent [text], which [objectId] then stands for in the
/// edit; a remove; a reparent under the parent [text]; a key of the property
/// [property] on the open timeline, with [text] its frame, value and
/// interpolation; an unkey of the frame in [text]; a createScripted, a create
/// of an object run by the script [property]; an input, which sets the
/// input [property] of the object's script as a property change does; a bind
/// of the property [property] to the view model path [text]; or an unbind of
/// the property [property].
class EditorObjectChange {
  final String objectId;
  final String property;
  final double number;
  final String? text;
  final EditorObjectChangeKind kind;
  final double x;
  final double y;
  const EditorObjectChange(
    this.objectId,
    this.property,
    this.number,
    this.text, {
    this.kind = EditorObjectChangeKind.property,
    this.x = 0,
    this.y = 0,
  });
}

/// An edit a section committed, as property changes to apply as one undo
/// step. [valid] is false when an operation did not read as a change; either
/// way the editor answers with [EditorView.editDone].
/// A window a command's run asked for (EditorContext.openWindow): [name], for
/// [PopoutView.open] on the command's view, shown as [mode] says
/// ('floating' or 'tab') under [title] (empty for the command's name), a
/// floating window [width] by [height] below its header where those are
/// positive.
class CommandWindowRequest {
  final String name;
  final String mode;
  final String title;
  final double width;
  final double height;

  const CommandWindowRequest({
    required this.name,
    this.mode = 'floating',
    this.title = '',
    this.width = 0,
    this.height = 0,
  });

  /// As the std hands it over: mode, title and "width height" on a line each,
  /// then the name, which may hold anything. Null for text that isn't one.
  static CommandWindowRequest? parse(String text) {
    final lines = text.split('\n');
    if (lines.length < 4) {
      return null;
    }
    final sides = lines[2].split(' ');
    double side(int i) =>
        i < sides.length ? double.tryParse(sides[i]) ?? 0 : 0;
    return CommandWindowRequest(
      mode: lines[0] == 'tab' ? 'tab' : 'floating',
      title: lines[1],
      width: side(0),
      height: side(1),
      name: lines.sublist(3).join('\n'),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is CommandWindowRequest &&
      other.name == name &&
      other.mode == mode &&
      other.title == title &&
      other.width == width &&
      other.height == height;

  @override
  int get hashCode => Object.hash(name, mode, title, width, height);

  @override
  String toString() =>
      'CommandWindowRequest($name, $mode, "$title", ${width}x$height)';
}

class ObjectViewEdit {
  final String label;
  final List<EditorObjectChange> changes;
  final bool valid;
  const ObjectViewEdit(this.label, this.changes, this.valid);
}

/// A section of an AnimaScript ObjectInspector for the selected objects,
/// driven natively by rive::ObjectViewHost. The host draws its fields.
abstract class ObjectView extends EditorView {
  /// Null when the module is disposed.
  static ObjectView? make(EditorModule module) => makeObjectViewNative(module);

  /// Makes the section of the inspector registered under
  /// [inspectorScriptId] for [objects], with [file], what it reads of the
  /// file, when it reads that. False with [status] set when there is none.
  bool open({
    required String inspectorScriptId,
    required List<EditorObject> objects,
    List<String> artboards = const [],
    List<EditorObject>? file,
  });

  /// Opens the command registered under [commandScriptId] on [objects], with
  /// [file], every object in the file, when it reads that; the view's fields
  /// are its parameters. False with [status] set when there is none.
  bool openCommand({
    required String commandScriptId,
    required List<EditorObject> objects,
    List<String> artboards = const [],
    EditorTimeline? timeline,
    EditorArtboard? artboard,
    List<EditorObject> file = const [],
  });

  /// Runs the open command; its edits wait in [takeEdit].
  void runCommand();

  /// The window the open command's run asked for since the last call
  /// (EditorContext.openWindow), or null. Open it on this view with a
  /// [PopoutView]; the command stays open with it.
  CommandWindowRequest? takeWindowRequest();

  /// Activates the tool registered under [toolScriptId] on [objects], with
  /// [artboard] when one is being edited and [stage]. Its view draws on the
  /// stage and takes its input; its edits wait in [takeEdit]. False with
  /// [status] set when there is none or it declines.
  bool openTool({
    required String toolScriptId,
    required List<EditorObject> objects,
    required EditorStage stage,
    List<String> artboards = const [],
    EditorArtboard? artboard,
  });

  /// The stage moved under the open tool.
  void setToolStage(EditorStage stage);

  /// Whether the open tool asked to end since the last call.
  bool takeToolEnd();

  /// The open tool is ending; it hears so. Dispose it after.
  void toolDeactivated();

  /// How near the pointer, in screen pixels, the open tool picks
  /// (ToolView.pickRadius); 0 when it picks nothing, so the host asks no
  /// script.
  double toolPickRadius();

  /// Hands the open tool what the file's scripts reported under the pointer
  /// for the event about to reach it (EditorContext.hits), nearest first.
  void setToolHits(List<EditorHit> hits);

  /// Whether the host snaps the pointer for the open tool (ToolView.snaps).
  bool toolSnaps();

  /// What the open tool takes besides the pointer: bit 1 the wheel
  /// (ToolView.takesScroll), bit 2 keys (ToolView.takesKeys).
  int toolInput();

  /// Hands the open tool where the pointer snapped for the event about to
  /// reach it (EditorContext.snapped), in world space.
  void setToolSnap(double x, double y);

  /// The point a press of the open tool asked to drag
  /// (EditorContext.snapFrom) since the last call, or null.
  (double, double)? takeToolSnapFrom();

  /// The ids of what is selected in the editor, whatever kind of object it
  /// is (Selection.selected), for the view the next [open], [openCommand],
  /// [openTool] or [setObjects] opens or tells. A view never told keeps the
  /// list it has.
  void setSelected(List<String> ids);

  /// The selection, or a property of it, changed; and with [file], so did
  /// what a section that reads the file reads of it.
  void setObjects(List<EditorObject> objects, {List<EditorObject>? file});

  /// The first edit the section committed and has not heard back about.
  ObjectViewEdit? takeEdit();
}

/// Where an editor's stage is, for a [StageView]: names empty with none,
/// [time] in seconds, [x] and [y] the artboard's top left in world space,
/// [zoom] in screen pixels per world unit.
class EditorStage {
  final String artboard;
  final String animation;
  final double time;
  final double fps;
  final double x;
  final double y;
  final double zoom;
  final bool playing;
  const EditorStage({
    this.artboard = '',
    this.animation = '',
    this.time = 0,
    this.fps = 60,
    this.x = 0,
    this.y = 0,
    this.zoom = 1,
    this.playing = false,
  });

  @override
  bool operator ==(Object other) =>
      other is EditorStage &&
      other.artboard == artboard &&
      other.animation == animation &&
      other.time == time &&
      other.fps == fps &&
      other.x == x &&
      other.y == y &&
      other.zoom == zoom &&
      other.playing == playing;

  @override
  int get hashCode =>
      Object.hash(artboard, animation, time, fps, x, y, zoom, playing);
}

/// A view of an AnimaScript StageOverlay, driven natively by
/// rive::StageViewHost. The editor draws it among its stage's content, with
/// the renderer in world space.
abstract class StageView extends EditorView {
  /// Null when the module is disposed.
  static StageView? make(EditorModule module) => makeStageViewNative(module);

  /// Makes the view of the overlay registered under [overlayScriptId] for
  /// [stage]. False with [status] set when there is none.
  bool open({
    required String overlayScriptId,
    required EditorStage stage,
    List<String> artboards = const [],
  });

  /// The stage changed.
  void setStage(EditorStage stage);
}

/// A popout: a view another view on the same module made
/// (EditorView.window), driven natively by rive::PopoutViewHost. The editor
/// shows it in a floating window by the row that opened it. Its edits commit
/// to the view that opened it, so that view's subject applies them.
abstract class PopoutView extends EditorView {
  /// Null when the module is disposed.
  static PopoutView? make(EditorModule module) => makePopoutViewNative(module);

  /// Makes the popout [name] of [owner], which must be open on the same
  /// module. False with [status] set when it has none.
  bool open(EditorView owner, String name);

  /// The canvas it draws on, which may be larger than its window
  /// ([measure]); a size with no positive side is the window's.
  ({double width, double height}) canvasSize();

  /// Whether the popout asked to close since the last call.
  bool takeCloseRequest();

  /// Tells the popout why it is closing ('outside', 'selection', 'closed',
  /// 'host'), then closes it.
  void closeFor(String reason);
}

/// One field of an inspector section (see [EditorView.fields]).
class EditorField {
  final String name;

  /// 'number', 'bool', 'string', 'color' or 'enum'.
  final String type;
  final String label;

  /// The hints, in the order the section gave them.
  final List<(String, String)> hints;

  /// Whether it has a value to show, and whether the host may write it.
  final bool bound;
  final bool writable;

  const EditorField({
    required this.name,
    required this.type,
    required this.label,
    this.hints = const [],
    this.bound = false,
    this.writable = false,
  });

  /// The hint's value, null when the field has no such hint.
  String? hint(String key) {
    for (final (hintKey, value) in hints) {
      if (hintKey == key) {
        return value;
      }
    }
    return null;
  }

  Iterable<String> get hintKeys => hints.map((hint) => hint.$1);
}

enum EditorFieldGesture { begin, commit, cancel }
