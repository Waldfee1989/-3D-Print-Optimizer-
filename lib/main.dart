
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'mesh_renderer.dart';
import 'package:file_picker/file_picker.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'app_updates.dart';
import 'filament_inventory.dart';
import 'filament_scanner.dart';
import 'project_optimizer.dart';
import 'support_analysis.dart';
import 'model_3mf.dart';
import 'step_import.dart';
import 'print_geometry.dart';
import 'model_size_dialog.dart';
import 'build_plate.dart';
import 'printer_setup.dart';
import 'nozzles.dart';
import 'low_stock.dart';
import 'help_chat.dart';
import 'model_cut.dart';
import 'app_design.dart';
import 'studio_projects_page.dart';
import 'studio_project.dart';
import 'adapter_page.dart';
import 'adapter_request.dart';
import 'photo_measure_page.dart';
import 'photo_part_page.dart';
import 'package:flutter/services.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  LicenseRegistry.addLicense(() async* { yield LicenseEntryWithLineBreaks(['Manifold'],await rootBundle.loadString('assets/licenses/Manifold.txt'));for(final name in ['occt-import-js','occt','CuraEngine','Cura','GPL-3.0','CuraEngine-Clipper','CuraEngine-RapidJSON','CuraEngine-stb']){yield LicenseEntryWithLineBreaks([name],await rootBundle.loadString('assets/licenses/$name.txt'));} });
  runApp(const OptimizerApp());
}

Future<(String,Uint8List)?> chooseModelBytes(BuildContext context) async {
  final result = await FilePicker.platform.pickFiles(type: FileType.custom,
    allowedExtensions: ['stl','3mf','step','stp'],withData: false);
  if (result == null) return null;
  final file = result.files.single;
  final maximum = isStepFile(file.name)?maxStepBytes:100*1024*1024;
  if (file.size > maximum || (file.path != null && await File(file.path!).length() > maximum))
    throw FormatException(isStepFile(file.name)?'STEP-Dateien bis 20 MB werden unterstützt.':'Datei ist größer als 100 MB.');
  final bytes = file.bytes ?? (file.path == null ? null : await File(file.path!).readAsBytes());
  if (bytes == null) throw const FormatException('Datei konnte nicht gelesen werden.');
  if (bytes.length > maximum) throw FormatException(isStepFile(file.name)?'STEP-Dateien bis 20 MB werden unterstützt.':'Datei ist größer als 100 MB.');
  if(isStepFile(file.name)){
    if(!context.mounted)return null;
    final converted=await importStep(context,bytes,file.name);
    return converted==null?null:(file.name,converted);
  }
  return (file.name,bytes);
}
PlatePart readPlateModel((String,Uint8List) input)=>_MeshReader.plateInBackground(input);

Future<PlatePart?> pickPlatePart(BuildContext context) async {
  final input = await chooseModelBytes(context);
  return input == null ? null : compute(readPlateModel,input);
}

class OptimizerApp extends StatelessWidget {
  const OptimizerApp({super.key});
  @override Widget build(BuildContext context) => MaterialApp(
    title: '3D Print Optimizer',
    debugShowCheckedModeBanner: false,
    theme: studioTheme(),
    home: const HomePage(),
  );
}
class HomePage extends StatefulWidget {
  const HomePage({super.key});
  @override State<HomePage> createState() => _HomePageState();
}
class _HomePageState extends State<HomePage> {
  SharedPreferences? prefs;
  String printer = 'Anycubic Kobra S1', slicer = 'Anycubic Slicer Next', nozzle = '0.4';
  PrinterBed? bed;
  double lowStockThreshold = 200;
  bool configured = false;
  bool inventoryOpen = false;
  String qualityMode = 'Maximale Qualität';
  List<Map<String, dynamic>> stock = [];
  @override void initState() { super.initState(); load(); WidgetsBinding.instance.addPostFrameCallback((_) => checkForUpdates()); }
  bool checkingForUpdate = false;
  Future<void> checkForUpdates({bool manual = false}) async {
    if (!Platform.isAndroid || !mounted || checkingForUpdate) return;
    checkingForUpdate = true;
    try {
      final installed = await PackageInfo.fromPlatform();
      final update = await findAppUpdate(int.tryParse(installed.buildNumber) ?? 0);
      if (!mounted) return;
      if (update == null) {
        if (manual) ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Du verwendest bereits die aktuelle Version.')));
        return;
      }
      await showDialog<void>(context: context, barrierDismissible: false,
        builder: (_) => AppUpdateDialog(update: update));
    } catch (_) {
      // Startup remains usable without a connection; manual checks explain failures.
      if (manual && mounted) ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Updates konnten nicht geprüft werden. Bitte später erneut versuchen.')));
    } finally {
      checkingForUpdate = false;
    }
  }

  Future<void> load() async {
    final p = await SharedPreferences.getInstance();
    if (!mounted) return;
    setState(() {
      prefs = p; configured = p.getBool('configured') ?? false;
      printer = p.getString('printer') ?? printer;
      slicer = p.getString('slicer') ?? slicer;
      nozzle = p.getString('nozzle') ?? nozzle;
      qualityMode = p.getString('qualityMode') ?? qualityMode;
      bed = loadPrinterBed(p,printer);
      lowStockThreshold = p.getDouble(lowStockThresholdKey) ?? 200;
      try {
        stock = (jsonDecode(p.getString('stock') ?? '[]') as List)
            .map((e) => Map<String,dynamic>.from(e as Map)).toList();
      } catch (_) { stock = []; }
    });
  }
  Future<void> save() async {
    final p = prefs; if (p == null) return;
    await p.setBool('configured', configured);
    await p.setString('printer', printer);
    await p.setString('slicer', slicer);
    await p.setString('nozzle', nozzle);
    await p.setString('qualityMode', qualityMode);
    await p.setString('stock', jsonEncode(stock));
  }
  Future<void> setup() async {
    final result = await Navigator.push<PrinterSetup>(context,MaterialPageRoute(builder: (_) =>
      PrinterSetupPage(printer: printer,slicer: slicer,nozzle: nozzle,bed: bed)));
    if (result == null || !mounted || prefs == null) return;
    try {
      await savePrinterBed(prefs!,result.printer,result.bed);
      setState(() { printer = result.printer; slicer = result.slicer; nozzle = result.nozzle; bed = result.bed; configured = true; });
      await save();
    } catch (_) { if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Einrichtung konnte nicht gespeichert werden.'))); }
  }
  Future<void> addFilament({String barcode = '', int? index}) async {
    final p = prefs;
    if (p == null) return;
    final catalog = FilamentCatalog(p);
    final item = await showDialog<Map<String, dynamic>>(context: context,
      builder: (_) => FilamentEditor(barcode: barcode,
        profile: catalog.lookup(barcode, stock),
        existing: index == null ? null : stock[index]));
    if (item == null || !mounted) return;
    final next = [...stock];
    if (index == null) { next.add(item); } else { next[index] = item; }
    try {
      if (!await p.setString('stock', jsonEncode(next))) {
        throw const FormatException('Filamentlager konnte nicht gespeichert werden.');
      }
      if (mounted) setState(() => stock = next);
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Die Rolle konnte nicht gespeichert werden. Bitte erneut versuchen.')));
      return;
    }
    try { await catalog.remember(item); }
    catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('Rolle gespeichert. Die zusätzliche Barcode-Zuordnung konnte nicht gespeichert werden.')));
    }
  }

  Future<void> handleFilamentCode(String value) async {
    final code = filamentCode(value);
    if (!mounted || code.isEmpty) return;
    final matches = [for (var i = 0; i < stock.length; i++)
      if (filamentCode('${stock[i]['barcode'] ?? ''}') == code) i];
    if (matches.isNotEmpty) {
      final choice = await showDialog<int>(context: context, builder: (ctx) => AlertDialog(
        title: const Text('Barcode bereits im Lager'),
        content: SizedBox(width: double.maxFinite, child: ListView(shrinkWrap: true, children: [
          const Text('Vorhandene Rolle bearbeiten oder eine weitere Rolle hinzufügen?'),
          for (final i in matches) ListTile(
            title: Text('Rolle ${i + 1}: ${stock[i]['brand']} ${stock[i]['material']} ${stock[i]['color']}'),
            subtitle: Text('${stock[i]['grams']} g Restmenge'),
            onTap: () => Navigator.pop(ctx, i)),
        ])),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Abbrechen')),
          FilledButton(onPressed: () => Navigator.pop(ctx, -1), child: const Text('Neue Rolle')),
        ],
      ));
      if (choice == null || !mounted) return;
      await addFilament(barcode: code, index: choice < 0 ? null : choice);
    } else {
      await addFilament(barcode: code);
    }
  }

  Future<void> scanFilament() async {
    if (Platform.isWindows || Platform.isLinux) { await enterCode(); return; }
    final value = await Navigator.push<String>(context,
      MaterialPageRoute(builder: (_) => const FilamentScannerPage()));
    if (!mounted || value == null) return;
    if (value.isEmpty) { await enterCode(); }
    else { await handleFilamentCode(value); }
  }

  Future<void> enterCode() async {
    final value = await showDialog<String>(context: context,
      builder: (_) => const FilamentCodeDialog());
    if (!mounted || value == null) return;
    await handleFilamentCode(value);
  }

  Future<void> openModel() async {
    if (bed == null) await setup();
    if (!mounted || bed == null) return;
    await Navigator.push(context,MaterialPageRoute(builder: (_) => ModelPreviewPage(
      printer: printer,slicer: slicer,nozzle: nozzle,quality: qualityMode,bed: bed)));
  }
  Future<void> openBuildPlate() async {
    if (bed == null) await setup();
    if (!mounted || bed == null) return;
    await Navigator.push(context,MaterialPageRoute(builder: (_) => BuildPlatePage(pickPart: ()=>pickPlatePart(context),bed: bed!,printer: printer)));
  }
  void openLowStock() => Navigator.push(context,MaterialPageRoute(builder: (_) => LowStockPage(stock: stock,
    threshold: lowStockThreshold,onThresholdChanged: (value) { if (mounted) setState(() => lowStockThreshold = value); })));

  Future<void> openAdapter({AdapterDraft? initialDraft})async{
    if(bed==null){await setup();if(!mounted||bed==null)return;}
    final part=await Navigator.push<PlatePart>(context,MaterialPageRoute(builder:(_)=>AdapterPage(initialDraft:initialDraft)));
    if(part==null||!mounted)return;
    final project=StudioProject(id:DateTime.now().microsecondsSinceEpoch.toString(),name:part.name,
      printer:printer,slicer:slicer,nozzle:nozzle,bed:bed!,parts:[PlatePlacement(id:'0',part:part,x:bed!.width/2,y:bed!.depth/2)]);
    await Navigator.push(context,MaterialPageRoute(builder:(_)=>BuildPlatePage(pickPart:()=>pickPlatePart(context),project:project,openSettings:true)));
  }

  Future<void> openPhotoPart()async{
    if(bed==null){await setup();if(!mounted||bed==null)return;}
    final part=await Navigator.push<PlatePart>(context,MaterialPageRoute(builder:(_)=>const PhotoPartPage()));
    if(part==null||!mounted)return;
    final project=StudioProject(id:DateTime.now().microsecondsSinceEpoch.toString(),name:part.name,
      printer:printer,slicer:slicer,nozzle:nozzle,bed:bed!,parts:[PlatePlacement(id:'0',part:part,x:bed!.width/2,y:bed!.depth/2)]);
    await Navigator.push(context,MaterialPageRoute(builder:(_)=>BuildPlatePage(pickPart:pickPlatePart,project:project,openSettings:true)));
  }
  Future<void> openPartCreator()async{
    final choice=await showModalBottomSheet<int>(context:context,builder:(ctx)=>SafeArea(child:Column(mainAxisSize:MainAxisSize.min,children:[
      ListTile(leading:const Icon(Icons.photo_camera_outlined),title:const Text('Aus 4–8 Fotos'),subtitle:const Text('Fotos im Chat auswerten, STL importieren'),onTap:()=>Navigator.pop(ctx,0)),
      ListTile(leading:const Icon(Icons.design_services_outlined),title:const Text('Mit Maßvorlage'),subtitle:const Text('Runden Übergang direkt erstellen'),onTap:()=>Navigator.pop(ctx,1)),
      ListTile(leading:const Icon(Icons.straighten_outlined),title:const Text('Einzelnes Fotomaß'),subtitle:const Text('Sichtbare Strecke anhand einer Referenz schätzen'),onTap:()=>Navigator.pop(ctx,2)),
    ])));
    if(!mounted)return;
    if(choice==0)await openPhotoPart();else if(choice==1)await openAdapter();else if(choice==2)await openPhoto();
  }

  Future<void> openPhoto()async{
    final draft=await Navigator.push<AdapterDraft>(context,MaterialPageRoute(builder:(_)=>const PhotoMeasurePage()));
    if(draft!=null&&mounted)await openAdapter(initialDraft:draft);
  }

  @override Widget build(BuildContext context) => PopScope(
    canPop: !inventoryOpen, onPopInvokedWithResult: (didPop, result) {
      if (!didPop && inventoryOpen) setState(() => inventoryOpen = false);
    }, child: Scaffold(
    appBar: AppBar(title: Text(inventoryOpen ? 'Filamentlager' : 'Print Optimizer'),
      leading: inventoryOpen ? IconButton(tooltip: 'Zur Startseite', icon: const Icon(Icons.arrow_back),
        onPressed: () => setState(() => inventoryOpen = false)) : null,
      actions: [
        IconButton(tooltip: 'Druckhilfe',onPressed: () => Navigator.push(context,MaterialPageRoute(builder: (_) => const HelpChatPage())),icon: const Icon(Icons.chat_bubble_outline)),
        IconButton(tooltip: 'Updates prüfen', onPressed: () => checkForUpdates(manual: true), icon: const Icon(Icons.system_update)),
        IconButton(tooltip: 'Einrichtung', onPressed: setup, icon: const Icon(Icons.settings_outlined)),
      ]),
    body: SafeArea(top: false, child: Center(child: ConstrainedBox(constraints: const BoxConstraints(maxWidth:960),child: prefs == null ? const Center(child: CircularProgressIndicator()) :
      ListView(padding: const EdgeInsets.fromLTRB(20, 8, 20, 24), children: [
        if (!inventoryOpen) ...[
          const SizedBox(height:8),
          StudioHero(onOpen:openModel),
          const SizedBox(height:10),
          Row(children:[
            Expanded(child:OutlinedButton.icon(onPressed:openPartCreator,icon:const Icon(Icons.auto_awesome_outlined),label:const Text('Bauteil erstellen',textAlign:TextAlign.center))),
            const SizedBox(width:10),Expanded(child:OutlinedButton.icon(onPressed:openPhotoPart,icon:const Icon(Icons.photo_camera_outlined),label:const Text('Fotos zu STL'))),
          ]),
          const StudioHeading('Deine Werkzeuge',subtitle:'Vorbereiten, organisieren, loslegen.'),
          StudioTools(children:[
            StudioTool(title:'Druckplatte',subtitle:'Mehrere Teile zusammenstellen',icon:Icons.dashboard_customize_outlined,
              color:const Color(0xffda6b37),onTap:openBuildPlate),
            StudioTool(title:'Druckprojekte',subtitle:'Gespeicherte Einstellungen',icon:Icons.folder_copy_outlined,
              color:studioPurple,onTap:()=>Navigator.push(context,MaterialPageRoute(builder:(_)=>StudioProjectsPage(pickPart:()=>pickPlatePart(context))))),
            StudioTool(title:'Meine Düsen',subtitle:'Dein Bestand, passend zum Druck',icon:Icons.settings_input_component_outlined,
              color:const Color(0xff3776be),onTap:()=>Navigator.push(context,MaterialPageRoute(builder:(_)=>NozzleInventoryPage(printer:printer,installed:nozzle)))),
            StudioTool(title:'Filamentlager',subtitle:'${stock.length} Rollen · ${reorderFilaments(stock,lowStockThreshold).length} nachbestellen',
              icon:Icons.cyclone_outlined,color:const Color(0xff18867a),onTap:()=>setState(()=>inventoryOpen=true)),
          ]),
          const StudioHeading('Dein Drucker'),
          Card(child: Padding(padding: const EdgeInsets.all(16), child: Column(
            crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [const Icon(Icons.print_outlined, size: 20), const SizedBox(width: 10),
                Expanded(child: Text(printer, style: const TextStyle(fontWeight: FontWeight.w600))),
                Text('$nozzle mm', style: TextStyle(color: Theme.of(context).colorScheme.primary))]),
              const SizedBox(height: 8), Text(slicer, style: const TextStyle(color: studioMuted)),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(isExpanded: true,initialValue: qualityMode,
                decoration: const InputDecoration(labelText: 'Standard-Druckmodus'),
                items: ['Maximale Qualität', 'Ausgewogen', 'Schneller Druck']
                  .map((mode) => DropdownMenuItem(value: mode, child: Text(mode))).toList(),
                onChanged: (value) async {
                  if (value == null) return;
                  setState(() => qualityMode = value); await save();
                }),
              if (!configured) TextButton.icon(onPressed: setup, icon: const Icon(Icons.settings_outlined),
                label: const Text('Drucker einrichten')),
            ]))),
        ] else ...[
          const Text('Dein Material.\nAlles im Blick.', style: TextStyle(fontSize: 30, height:1.15,letterSpacing:-.7,fontWeight: FontWeight.w800)),
          const SizedBox(height: 16),
          FilledButton.icon(onPressed: scanFilament, icon: const Icon(Icons.qr_code_scanner), label: const Text('Barcode scannen')),
          const SizedBox(height: 10),
          Wrap(spacing: 8, runSpacing: 8, children: [
            OutlinedButton.icon(onPressed: enterCode, icon: const Icon(Icons.keyboard), label: const Text('Filamentcode eingeben')),
            OutlinedButton.icon(onPressed: () => addFilament(), icon: const Icon(Icons.add), label: const Text('Manuell hinzufügen')),
          ]),
          const SizedBox(height: 18),
          Card(child: ListTile(leading: const Icon(Icons.shopping_cart_outlined),title: Text('Nachbestellen: ${reorderFilaments(stock,lowStockThreshold).length} Filamente'),
            subtitle: Text('Grenze: ${lowStockThreshold.toStringAsFixed(0)} g · gleiche Filamente zusammengezählt'),onTap: openLowStock,trailing: const Icon(Icons.chevron_right))),
          for (var i = 0; i < stock.length; i++) Card(child: ListTile(
            contentPadding: const EdgeInsets.all(14),
            leading: CircleAvatar(backgroundColor: Theme.of(context).colorScheme.primaryContainer,
              child: const Icon(Icons.cyclone)),
            title: Text('${stock[i]['brand']} ${stock[i]['material']} ${stock[i]['color']}'),
            subtitle: Text('${stock[i]['grams']} g${(stockGrams(stock[i]['grams']) ?? double.infinity) <= lowStockThreshold ? ' · Fast leer' : ''} · ${stock[i]['barcode']}'),
            onTap: () => addFilament(index: i),
            trailing: Row(mainAxisSize: MainAxisSize.min, children: [
              IconButton(tooltip: 'Restmenge bearbeiten', icon: const Icon(Icons.edit_outlined), onPressed: () => addFilament(index: i)),
              IconButton(tooltip: 'Rolle löschen', icon: const Icon(Icons.delete_outline), onPressed: () async {
                final next = [...stock]..removeAt(i);
                if (await prefs!.setString('stock', jsonEncode(next)) && mounted) setState(() => stock = next);
              }),
            ]))),
          if (stock.isEmpty) const Padding(padding: EdgeInsets.symmetric(vertical: 40), child: Column(children: [
            Icon(Icons.cyclone, size: 56, color: Color(0xff6ee7d8)), SizedBox(height: 16),
            Text('Dein Lager ist noch leer.', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600)),
            Text('Scanne deine erste Rolle oder füge sie manuell hinzu.'),
          ])),
        ],
      ])))),
  ));
}


// Modellvorschau: lokale Dateien; keine Cloud-Uebertragung.
class _V3 {
  const _V3(this.x, this.y, this.z);
  final double x, y, z;
}

class _Triangle {
  const _Triangle(this.a, this.b, this.c);
  final _V3 a, b, c;
}

class _Mesh {
  _Mesh(this.faces, this.minimum, this.maximum, this.totalFaces);
  final List<_Triangle> faces;
  final _V3 minimum, maximum;
  final int totalFaces;
  SupportAssessment supports = const SupportAssessment('Im Slicer prüfen', 'Noch nicht geprüft.');
  late Float32List sourceVertices = _normalizedVertices();
  Float32List? posedVertices;
  int printAxis = 0;
  _V3? poseSize;
  Float32List get renderVertices => posedVertices ?? sourceVertices;
  double get radius => math.max(.001, math.sqrt(sourceSize.x*sourceSize.x+sourceSize.y*sourceSize.y+sourceSize.z*sourceSize.z)/2);
  _Mesh oriented(Float32List pose, SupportAssessment assessment, int axis, (double,double,double) extent) {
    final copy = _Mesh(faces,minimum,maximum,totalFaces);
    copy.sourceVertices = sourceVertices;
    copy.posedVertices = pose; copy.printAxis = axis; copy.supports = assessment;
    copy.poseSize = _V3(extent.$1*radius,extent.$2*radius,extent.$3*radius);
    return copy;
  }

  Float32List _normalizedVertices() {
    final center = _V3(minimum.x / 2 + maximum.x / 2,
        minimum.y / 2 + maximum.y / 2, minimum.z / 2 + maximum.z / 2);
    final extent = sourceSize;
    final radius = math.max(.001, math.sqrt(extent.x * extent.x +
        extent.y * extent.y + extent.z * extent.z) / 2);
    final result = Float32List(faces.length * 9);
    var index = 0;
    for (final face in faces) {
      for (final vertex in [face.a, face.b, face.c]) {
        result[index++] = (vertex.x - center.x) / radius;
        result[index++] = (vertex.y - center.y) / radius;
        result[index++] = (vertex.z - center.z) / radius;
      }
    }
    return result;
  }

  _V3 get sourceSize => _V3(maximum.x-minimum.x, maximum.y-minimum.y, maximum.z-minimum.z);
  _V3 get size => poseSize ?? sourceSize;
}

class _MeshReader {
  static PlatePart plateInBackground((String,Uint8List) input) {
    final mesh = fromBytes(input.$1,input.$2);
    return PlatePart(name: input.$1,vertices: mesh.sourceVertices,unitScale: mesh.radius,
      width: mesh.size.x,depth: mesh.size.y,height: mesh.size.z);
  }
  static _Mesh inBackground((String, Uint8List) input) {
    final parsed = fromBytes(input.$1, input.$2);
    // Prepare the render buffer on the worker too, before returning to the UI.
    parsed.supports = assessSupports(parsed.renderVertices);
    return parsed;
  }

  static _Mesh fromBytes(String name, Uint8List bytes) {
    if (name.toLowerCase().endsWith('.3mf')) return _from3mf(bytes);
    return _fromStl(bytes);
  }

  static _Mesh _fromStl(Uint8List bytes) {
    if (bytes.length < 15) throw const FormatException('STL-Datei ist zu klein.');
    if (bytes.length >= 84) {
      final view = ByteData.sublistView(bytes);
      final count = view.getUint32(80, Endian.little);
      if (count > 0 && 84 + count * 50 == bytes.length) {
        final all = <_Triangle>[];
        for (var i = 0; i < count; i++) {
          final pos = 84 + i * 50 + 12;
          _V3 v(int at) => _V3(view.getFloat32(at, Endian.little),
              view.getFloat32(at + 4, Endian.little),
              view.getFloat32(at + 8, Endian.little));
          all.add(_Triangle(v(pos), v(pos + 12), v(pos + 24)));
        }
        return _summarize(all);
      }
    }
    final content = utf8.decode(bytes, allowMalformed: true);
    final matches = RegExp(r'vertex\s+([-+\d.eE]+)\s+([-+\d.eE]+)\s+([-+\d.eE]+)',
        caseSensitive: false).allMatches(content);
    final vertices = <_V3>[];
    for (final m in matches) {
      vertices.add(_V3(double.parse(m[1]!), double.parse(m[2]!),
          double.parse(m[3]!)));
    }
    if (vertices.isEmpty || vertices.length % 3 != 0) {
      throw const FormatException('Keine gültigen STL-Dreiecke gefunden.');
    }
    return _summarize([
      for (var i = 0; i < vertices.length; i += 3)
        _Triangle(vertices[i], vertices[i + 1], vertices[i + 2])
    ]);
  }

  static _Mesh _from3mf(Uint8List bytes) {
    final vertices = readThreeMfTriangles(bytes);
    final faces = <_Triangle>[];
    for (var i = 0; i < vertices.length; i += 9) {
      _V3 point(int offset) => _V3(vertices[offset],vertices[offset+1],vertices[offset+2]);
      faces.add(_Triangle(point(i),point(i+3),point(i+6)));
    }
    return _summarize(faces);
  }

  static _Mesh _summarize(List<_Triangle> all) {
    if (all.isEmpty) throw const FormatException('Leeres Modell.');
    var minX = double.infinity, minY = double.infinity, minZ = double.infinity;
    var maxX = double.negativeInfinity, maxY = double.negativeInfinity,
        maxZ = double.negativeInfinity;
    for (final t in all) {
      for (final v in [t.a, t.b, t.c]) {
        if (!v.x.isFinite || !v.y.isFinite || !v.z.isFinite) {
          throw const FormatException('Ungültige Modellkoordinaten.');
        }
        minX = math.min(minX, v.x); maxX = math.max(maxX, v.x);
        minY = math.min(minY, v.y); maxY = math.max(maxY, v.y);
        minZ = math.min(minZ, v.z); maxZ = math.max(maxZ, v.z);
      }
    }
    return _Mesh(all, _V3(minX, minY, minZ),
        _V3(maxX, maxY, maxZ), all.length);
  }
}

class ModelPreviewPage extends StatefulWidget {
  const ModelPreviewPage({super.key, this.printer = 'Anycubic Kobra S1',
    this.slicer = 'Anycubic Slicer Next', this.nozzle = '0.4', this.quality = 'Maximale Qualität',this.bed,this.projectRepository});
  final String printer, slicer, nozzle, quality;
  final PrinterBed? bed;
  final StudioProjectRepository? projectRepository;
  @override State<ModelPreviewPage> createState() => _ModelPreviewPageState();
}

class _ModelPreviewPageState extends State<ModelPreviewPage> {
  _Mesh? mesh;
  PrinterBed? get printerBed => widget.bed ?? knownPrinterBed(widget.printer);
  String? fileName, error;
  String projectId = DateTime.now().microsecondsSinceEpoch.toString();
  bool loading = false;
  bool showOverhangs = true;
  (int,List<(double,int)>)? layerColors;
  LayerColorPlan? colorPlan;
  bool colorPending=false;
  double modelScale = 1;
  double angleX = 25, angleY = 30, zoom = 1;
  final Map<int, Offset> _touches = {};
  double _gestureZoom = 1, _gestureSpan = 0;

  double _wrapAngle(double value) => (value + 180) % 360 - 180;

  double get _touchSpan {
    if (_touches.length < 2) return 0;
    final points = _touches.values.take(2).toList();
    return (points[0] - points[1]).distance;
  }

  void _startTouch(PointerDownEvent event) {
    _touches[event.pointer] = event.localPosition;
    _gestureZoom = zoom;
    _gestureSpan = _touchSpan;
  }

  void _moveTouch(PointerMoveEvent event) {
    final previous = _touches[event.pointer];
    if (previous == null) return;
    _touches[event.pointer] = event.localPosition;
    setState(() {
      if (_touches.length == 1) {
        final delta = event.localPosition - previous;
        angleY = _wrapAngle(angleY + delta.dx * .5);
        angleX = _wrapAngle(angleX + delta.dy * .5);
      } else if (_gestureSpan > 0) {
        zoom = (_gestureZoom * _touchSpan / _gestureSpan).clamp(.25, 5.0).toDouble();
      }
    });
  }

  void _endTouch(PointerEvent event) {
    _touches.remove(event.pointer);
    _gestureZoom = zoom;
    _gestureSpan = _touchSpan;
  }

  Future<void> openModel() async {
    setState(() { loading = true; error = null; });
    try {
      final input = await chooseModelBytes(context);
      if (input == null) return;
      final parsed = await compute(_MeshReader.inBackground,input);
      if (!mounted) return;
      setState(() { mesh = parsed; layerColors = null; colorPlan=null; colorPending=false; fileName = input.$1; projectId = DateTime.now().microsecondsSinceEpoch.toString(); modelScale = 1; angleX = 25; angleY = 30; zoom = 1; });
    } catch (e) {
      if (mounted) setState(() => error = 'Datei konnte nicht geöffnet werden: $e');
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  Future<void> optimizeOrientation() async {
    final m = mesh;
    if (m == null || loading || !m.supports.valid) return;

    setState(() { loading = true; error = null; });
    try {
      // The candidate is relative to the current pose. Keep the original
      // source buffer shared and rotate only its compact preview buffer.
      final result = await compute(orientForPrinter,(m.renderVertices,m.supports,m.radius*modelScale,printerBed));
      if (!mounted) return;
      final copy = m.oriented(result.$1,result.$2,-1,result.$3);
      setState(() { mesh = copy; layerColors = null; colorPlan=null; colorPending=false; angleX = 25; angleY = 30; zoom = 1; });
    } catch (e) { if (mounted) setState(() => error = 'Drucklage: $e'); }
    finally { if (mounted) setState(() => loading = false); }
  }
  Future<void> restorePrintPose() async {
    final m = mesh;
    if (m == null || loading) return;
    setState(() => loading = true);
    try {
      final result = await compute(orientPrintModel,(m.sourceVertices,0));
      if (mounted) setState(() { mesh = m.oriented(result.$1,result.$2,0,result.$3); layerColors = null; colorPlan=null; colorPending=false; });
    } finally { if (mounted) setState(() => loading = false); }
  }
  Future<void> editSize(bool width) async {
    final m = mesh;
    if (m == null || loading) return;
    final scale = await showDialog<double>(context: context, builder: (_) =>
      ModelSizeDialog(scale: modelScale,width: m.size.x,editWidth: width));
    if (mounted && scale != null) setState(() { modelScale = scale; layerColors = null; colorPlan=null; colorPending=false; });
  }
  Future<void> cutModel() async {
    final m = mesh;
    if (m == null || loading || printerBed == null) return;
    final parts = await requestModelCut(context,PlatePart(name: fileName ?? 'Modell',vertices: m.renderVertices,
      unitScale: m.radius,width: m.size.x,depth: m.size.y,height: m.size.z),modelScale,bed: printerBed);
    if (!mounted || parts == null) return;
    await Navigator.push(context,MaterialPageRoute(builder: (_) => BuildPlatePage(pickPart: ()=>pickPlatePart(context),bed: printerBed!,printer: widget.printer,initialParts: parts)));
  }
  Future<void> saveModel() async {
    final m = mesh;
    if (m == null || loading) return;
    setState(() { loading = true; error = null; });
    try {
      final bytes = await compute(encodePrintStl,(m.renderVertices,m.radius*modelScale));
      if (!mounted) return;
      final base = (fileName ?? 'Modell').replaceAll(RegExp(r'[^a-zA-Z0-9._-]'),'_');
      final target = await FilePicker.platform.saveFile(dialogTitle: 'Modell speichern',
        fileName: '${base}_angepasst.stl',type: FileType.custom,allowedExtensions: ['stl'],bytes: bytes);
      if (target == null) return;
      if (Platform.isWindows || Platform.isLinux || Platform.isMacOS) await File(target).writeAsBytes(bytes,flush: true);
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Neue STL-Datei mit Größe und Drucklage gespeichert.')));
    } catch (_) { if (mounted) setState(() => error = 'Modelldatei konnte nicht gespeichert werden.'); }
    finally { if (mounted) setState(() => loading = false); }
  }

  double? _suggestColorHeight(_Mesh m, double? layer) {
    if (layer == null || !layer.isFinite || layer < .05 || layer > 1) return null;
    final vertices = m.renderVertices;
    final factor = m.radius * modelScale;
    final height = m.size.z * modelScale;
    final areas = <int,double>{};
    for (var i = 0; i + 8 < vertices.length; i += 9) {
      final z = vertices[i+2];
      if ((vertices[i+5]-z).abs()*factor > .001 || (vertices[i+8]-z).abs()*factor > .001) continue;
      final mm = z*factor + height/2;
      final n = (mm/layer).round();
      if (n < 1 || n*layer >= height-.001 || (mm-n*layer).abs() > .001) continue;
      final area = ((vertices[i+3]-vertices[i])*(vertices[i+7]-vertices[i+1]) -
        (vertices[i+4]-vertices[i+1])*(vertices[i+6]-vertices[i])).abs()/2;
      areas[n] = (areas[n] ?? 0) + area;
    }
    final ranked = areas.entries.toList()..sort((a,b)=>b.value.compareTo(a.value));
    if (ranked.isEmpty || ranked.first.value <= 0 ||
      (ranked.length > 1 && ranked.first.value < 2*ranked[1].value)) return null;
    return ranked.first.key*layer;
  }

  Future<void> openWorkspace()async{
    final m=mesh,bed=printerBed;if(m==null||bed==null)return;
    if(colorPending){ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content:Text('Bitte Farbplan bestätigen oder Farbwechsel deaktivieren.')));return;}
    final name=fileName??'Modell';
    final part=PlatePart(name:name,vertices:m.renderVertices,unitScale:m.radius,width:m.size.x,depth:m.size.y,height:m.size.z);
    final recipe=PrintProject(id:projectId,fileName:name,
      dimensions:'${(m.size.x*modelScale).toStringAsFixed(2)} × ${(m.size.y*modelScale).toStringAsFixed(2)} × ${(m.size.z*modelScale).toStringAsFixed(2)} mm',
      bed:bed,modelScale:modelScale,orientation:m.printAxis==0?'Wie in der Datei':'Optimiert · angepasste STL verwenden',
      printer:widget.printer,slicer:widget.slicer,nozzle:widget.nozzle,priority:widget.quality,supportStatus:m.supports.status,supportReason:m.supports.reason);
    final project=StudioProject(id:projectId,name:name,printer:widget.printer,slicer:widget.slicer,nozzle:widget.nozzle,bed:bed,
      parts:[PlatePlacement(id:'0',part:part,x:bed.width/2,y:bed.depth/2,scale:modelScale)],recipe:recipe,colorPlan:colorPlan);
    await Navigator.push(context,MaterialPageRoute(builder:(_)=>BuildPlatePage(pickPart:()=>pickPlatePart(context),project:project,openSettings:true,repository:widget.projectRepository)));
  }

  @override Widget build(BuildContext context) {
    final m = mesh;
    return Scaffold(
      appBar: AppBar(title: const Text('Modell'), actions: [
        TextButton(onPressed: m == null || loading ? null : saveModel, child: const Text('Datei speichern')),
        TextButton(onPressed:m==null||loading||printerBed==null?null:openWorkspace,child:const Text('OK')),
      ]),
      body: SafeArea(top: false, child: ListView(padding: const EdgeInsets.all(16), children: [
        FilledButton.icon(onPressed: loading ? null : openModel,
          icon: const Icon(Icons.folder_open),
          label: Text(loading ? 'Datei wird geladen...' : 'STL / 3MF / STEP auswählen')),
        if (error != null) Padding(padding: const EdgeInsets.all(12),
          child: Text(error!, style: TextStyle(color: Theme.of(context).colorScheme.error))),
        if (m != null) ...[
          const SizedBox(height: 12),
          Text(fileName ?? 'Modell', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 12),
          Container(height: math.max(280,math.min(440,MediaQuery.sizeOf(context).height*.42)), decoration: BoxDecoration(
            color: const Color(0xff1c1a2d),
            borderRadius: BorderRadius.circular(24)),
            child: ClipRRect(borderRadius: BorderRadius.circular(24),
              child: RawGestureDetector(
                // Claim touches inside the preview so vertical rotation does
                // not become a ListView scroll. Scrolling outside still works.
                gestures: {
                  EagerGestureRecognizer:
                    GestureRecognizerFactoryWithHandlers<EagerGestureRecognizer>(
                      () => EagerGestureRecognizer(), (_) {}),
                },
                child: Listener(
                  behavior: HitTestBehavior.opaque,
                  onPointerDown: _startTouch,
                  onPointerMove: _moveTouch,
                  onPointerUp: _endTouch,
                  onPointerCancel: _endTouch,
                child: LayoutBuilder(builder: (context, constraints) {
                  // Bound raster work while retaining the viewport aspect ratio.
                  final factor = math.min(1.0, 480 / math.max(
                      constraints.maxWidth, constraints.maxHeight));
                  return CustomPaint(painter: const StudioViewportPainter(),child: _SurfacePreview(mesh: m, angleX: angleX, angleY: angleY,
                    zoom: zoom, showOverhangs: showOverhangs, layerColors: layerColors, modelScale: modelScale, width: math.max(1, (constraints.maxWidth * factor).round()),
                    height: math.max(1, (constraints.maxHeight * factor).round())));
                }))))),
          const SizedBox(height: 8),
          const Row(children:[Icon(Icons.touch_app_outlined,size:16,color:studioMuted),SizedBox(width:6),Expanded(child:Text('Drehen · Zoomen',style:TextStyle(color:studioMuted,fontSize:13)))]),
          Text('Zoom: ${(zoom * 100).round()} %'),
          Slider(value: zoom, min: .25, max: 5,
            onChanged: (v) => setState(() => zoom = v)),
          const SizedBox(height: 12),
          Text('Horizontal drehen: ${angleY.round()}°'),
          Slider(value: angleY, min: -180, max: 180,
            onChanged: (v) => setState(() => angleY = v)),
          Text('Vertikal drehen: ${angleX.round()}°'),
          Slider(value: angleX, min: -180, max: 180,
            onChanged: (v) => setState(() => angleX = v)),
          OutlinedButton(onPressed: () => setState(() { angleX = 25; angleY = 30; zoom = 1; }),
            child: const Text('Ansicht zurücksetzen')),
          const StudioHeading('Größe & Bauraum'),
          Text('Größe: ${(modelScale*100).toStringAsFixed(1)} %'),
          if (printerBed != null &&
            (m.size.x*modelScale > printerBed!.width || m.size.y*modelScale > printerBed!.depth || m.size.z*modelScale > printerBed!.height))
            Text('Modell ist größer als der Bauraum von ${widget.printer}.', style: TextStyle(color: Theme.of(context).colorScheme.error)),
          Text('Abmessungen: ${(m.size.x*modelScale).toStringAsFixed(2)} × ${(m.size.y*modelScale).toStringAsFixed(2)} × ${(m.size.z*modelScale).toStringAsFixed(2)} mm'),
          Wrap(spacing: 8, runSpacing: 8, children: [
            OutlinedButton(onPressed: loading ? null : () => editSize(false), child: const Text('Größe in %')),
            OutlinedButton(onPressed: loading || m.size.x <= 0 ? null : () => editSize(true), child: const Text('Breite in mm')),
            if (modelScale != 1) TextButton(onPressed: () => setState(() { modelScale = 1; layerColors = null; colorPlan=null; colorPending=false; }), child: const Text('Originalgröße')),
          ]),
          const Text('Proportionen bleiben erhalten. Oben als neue STL speichern.'),
          if (Platform.isAndroid) OutlinedButton.icon(onPressed: loading || printerBed == null ? null : cutModel,
            icon: const Icon(Icons.content_cut),label: const Text('Teilen & verbinden')),
          if (printerBed != null) Text('Bauraum: ${printerBed!.width} × ${printerBed!.depth} × ${printerBed!.height} mm'),
          OutlinedButton.icon(onPressed: loading || printerBed == null ? null : () => Navigator.push(context,MaterialPageRoute(builder: (_) =>
            BuildPlatePage(pickPart: ()=>pickPlatePart(context),bed: printerBed ?? const PrinterBed(250,250,250),printer: widget.printer,initialScale: modelScale,initialPart: PlatePart(name: fileName ?? 'Modell',
              vertices: m.renderVertices,unitScale: m.radius,width: m.size.x,depth: m.size.y,height: m.size.z)))),
            icon: const Icon(Icons.add),label: const Text('Weitere Datei auf Druckplatte hinzufügen')),
          const StudioHeading('Mehrfarbendruck'),
          _LayerColorSettings(modelHeight: m.size.z * modelScale, key: ValueKey('$projectId/$modelScale/${m.printAxis}'), onPreview: (value) => setState(() => layerColors = value), onPlan: (plan,pending) => setState(() {colorPlan=plan;colorPending=pending;}), suggestHeight: (layer) => _suggestColorHeight(m, layer)),
          const StudioHeading('Drucklage & Stützen'),
          SwitchListTile(contentPadding: EdgeInsets.zero, title: const Text('Überhänge rot anzeigen'),
            value: showOverhangs, onChanged: m.supports.valid ? (value) => setState(() => showOverhangs = value) : null),
          OutlinedButton(onPressed: () => setState(() { angleX = 180; angleY = 0; zoom = 1; }), child: const Text('Unterseite ansehen')),
          FilledButton.icon(onPressed: loading || !m.supports.valid ? null : optimizeOrientation,
            icon: const Icon(Icons.screen_rotation_alt), label: const Text('Automatisch ausrichten')),
          if (m.printAxis != 0) TextButton(onPressed: loading ? null : restorePrintPose, child: const Text('Original-Drucklage')),
          const Text('Vergleich von Drucklagen nach Überhangfläche, Auflagefläche und Bauraum. Kein Festigkeitsnachweis.'),

          Text('Dreiecke: ${m.totalFaces}'),
          Text('Stützen: ${m.supports.status}'),
          if (m.supports.valid) Text('Kritische Fläche: ${(m.supports.overhangFraction*100).toStringAsFixed(1)} % der Oberfläche'),
          Text(m.supports.reason),
          const Text('Drehen mit dem Finger ändert nur die Ansicht. Optimierte Drucklage und Größe oben als neue STL speichern. STL enthält keine 3MF-Farben.'),
          const SizedBox(height: 12),
          const Text('Originaldatei bleibt unverändert. Stützenhinweis im Slicer prüfen.'),
        ] else if (!loading) ...[
          const SizedBox(height: 32),
          const Icon(Icons.view_in_ar, size: 64),
          const SizedBox(height: 12),
          const Center(child: Text('Öffne eine STL-, 3MF- oder STEP-Datei.')),
        ],
      ])),
    );
  }
}

class _SurfacePreview extends StatefulWidget {
  const _SurfacePreview({required this.mesh, required this.angleX,
    required this.angleY, required this.zoom, required this.showOverhangs, required this.width, required this.height, this.layerColors, this.modelScale = 1});
  final _Mesh mesh;
  final double angleX, angleY, zoom;
  final bool showOverhangs;
  final (int,List<(double,int)>)? layerColors;
  final double modelScale;
  final int width, height;

  @override State<_SurfacePreview> createState() => _SurfacePreviewState();
}

class _SurfacePreviewState extends State<_SurfacePreview> {
  ui.Image? _image;
  String? _error;
  int _revision = 0;
  bool _rendering = false;

  @override void initState() { super.initState(); _requestRender(); }

  @override void didUpdateWidget(covariant _SurfacePreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.mesh != widget.mesh || oldWidget.angleX != widget.angleX ||
        oldWidget.angleY != widget.angleY || oldWidget.zoom != widget.zoom || oldWidget.showOverhangs != widget.showOverhangs ||
        oldWidget.layerColors != widget.layerColors || oldWidget.modelScale != widget.modelScale || oldWidget.width != widget.width || oldWidget.height != widget.height) {
      _requestRender();
    }
  }

  void _requestRender() {
    _revision++;
    if (!_rendering) unawaited(_render());
  }

  Future<void> _render() async {
    _rendering = true;
    try {
      while (mounted) {
        final revision = _revision;
        final mesh = widget.mesh;
        final request = MeshRenderRequest(widget.mesh.renderVertices,
            widget.width, widget.height, widget.angleX, widget.angleY, widget.zoom,
            overhangFaces: widget.showOverhangs ? mesh.supports.overhangFaces : null,
            colorBands: [for (final band in widget.layerColors?.$2 ?? const <(double,int)>[]) (band.$1 / (mesh.radius * widget.modelScale) - mesh.size.z / (2 * mesh.radius), band.$2)],
            lowerColor: widget.layerColors?.$1 ?? 0x222222);
        final pixels = await compute(renderMesh, request);
        if (!mounted) return;
        if (mesh != widget.mesh) continue;
        final completer = Completer<ui.Image>();
        ui.decodeImageFromPixels(pixels, request.width, request.height,
            ui.PixelFormat.rgba8888, completer.complete);
        final image = await completer.future;
        if (!mounted || mesh != widget.mesh) {
          image.dispose();
          if (!mounted) return;
          continue;
        }
        final previous = _image;
        setState(() { _image = image; _error = null; });
        if (previous != null) {
          WidgetsBinding.instance.addPostFrameCallback((_) => previous.dispose());
        }
        if (revision == _revision) break;
      }
    } catch (_) {
      if (mounted) setState(() => _error = 'Vorschau konnte nicht berechnet werden.');
    } finally {
      _rendering = false;
    }
  }

  @override void dispose() { _image?.dispose(); super.dispose(); }

  @override Widget build(BuildContext context) => RepaintBoundary(
    child: Stack(fit: StackFit.expand, children: [
      if (_image != null) RawImage(image: _image, fit: BoxFit.fill,
        filterQuality: FilterQuality.medium),
      if (_image == null && _error == null)
        const Center(child: CircularProgressIndicator()),
      if (_error != null) Center(child: Text(_error!,style:const TextStyle(color:Colors.white70))),
    ]));
}

class _LayerColorSettings extends StatefulWidget {
  const _LayerColorSettings({super.key, required this.modelHeight, required this.onPreview, required this.onPlan, required this.suggestHeight});
  final double? Function(double?) suggestHeight;
  final ValueChanged<(int,List<(double,int)>)?> onPreview;
  final void Function(LayerColorPlan?,bool) onPlan;
  final double modelHeight;
  @override
  State<_LayerColorSettings> createState() => _LayerColorSettingsState();
}

class _LayerColorSettingsState extends State<_LayerColorSettings> {
  bool enabled = false;
  void invalidate(){widget.onPlan(null,enabled);widget.onPreview(null);}
  final layer = TextEditingController(text: '0,2');
  final change = TextEditingController(text: '3,4');
  int first = 1, second = 2, count = 2, third = 3, fourth = 4;
  final change2 = TextEditingController(text: '3,6'), change3 = TextEditingController(text: '3,8');
  String thirdColor = 'Rot', fourthColor = 'Blau';
  final colors = <String>['Schwarz', 'Weiß', 'Rot', 'Blau', 'Grün', 'Gelb', 'Grau', 'Rosa'];
  String firstColor = 'Schwarz', secondColor = 'Weiß';
  double? parse(TextEditingController c) => double.tryParse(c.text.replaceAll(',', '.'));
  Future<void> suggestHeight() async {
    final suggestion = widget.suggestHeight(parse(layer));
    if (suggestion == null) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Keine eindeutige erhöhte Fläche gefunden. Höhe manuell wählen.')));
      return;
    }
    setState(() => change.text = suggestion.toStringAsFixed(3).replaceAll('.', ','));
    invalidate();
  }

  @override
  void dispose() { layer.dispose(); change.dispose(); change2.dispose(); change3.dispose(); super.dispose(); }
  @override
  Widget build(BuildContext context) {
    final h = parse(layer), z = parse(change);
    final z2 = parse(change2), z3 = parse(change3);
    bool boundary(double? v, double? previous) => h != null && h.isFinite && h > 0 && v != null && v.isFinite && previous != null && v > previous && v < widget.modelHeight && (v/h-(v/h).round()).abs()<.00001;
    final slots = [first,second,if(count>=3) third,if(count>=4) fourth];
    final valid = slots.toSet().length == count && (count<3 || boundary(z2,z)) && (count<4 || boundary(z3,z2)) && h != null && z != null && h.isFinite && z.isFinite &&
      h >= .05 && h <= 1 && z >= h && z < widget.modelHeight &&
      (z / h - (z / h).round()).abs() < .00001 && first != second;
    final n = valid ? (z! / h!).round() : 0;
    Widget slot(int value, ValueChanged<int?> onChanged) => DropdownButton<int>(
      value: value, items: [for (var i = 1; i <= 4; i++) DropdownMenuItem(value: i, child: Text('ACE $i'))], onChanged: (v){onChanged(v);invalidate();});
    Widget color(String value, ValueChanged<String?> onChanged) => DropdownButton<String>(
      value: value, items: [for (final c in colors) DropdownMenuItem(value: c, child: Text(c))], onChanged: (v){onChanged(v);invalidate();});
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      SwitchListTile(contentPadding: EdgeInsets.zero, title: const Text('Farbwechsel nach Druckhöhe'),
        value: enabled, onChanged: (v) { setState(() => enabled = v); invalidate(); }),
      if (enabled) ...[
        DropdownButton<int>(value: count, items: [for (var i=2;i<=4;i++) DropdownMenuItem(value:i,child:Text('$i Farben'))], onChanged:(v){setState(()=>count=v!);invalidate();}),
        TextField(controller: layer, keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: const InputDecoration(labelText: 'Schichthöhe (mm)'), onChanged: (_) {setState(() {});invalidate();}),
        TextField(controller: change, keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: const InputDecoration(labelText: 'Wechselhöhe (mm)'), onChanged: (_) {setState(() {});invalidate();}),
        Wrap(spacing: 12, crossAxisAlignment: WrapCrossAlignment.center, children: [
          const Text('Unten'), slot(first, (v) => setState(() => first = v!)), color(firstColor, (v) => setState(() => firstColor = v!)),
        ]),
        Wrap(spacing: 12, crossAxisAlignment: WrapCrossAlignment.center, children: [
          const Text('Oben'), slot(second, (v) => setState(() => second = v!)), color(secondColor, (v) => setState(() => secondColor = v!)),
        ]),
        if(count>=3)...[
          TextField(controller:change2,keyboardType:const TextInputType.numberWithOptions(decimal:true),decoration:const InputDecoration(labelText:'Zweite Wechselhöhe (mm)'),onChanged:(_){setState((){});invalidate();}),
          Wrap(spacing:12,children:[const Text('Farbe 3'),slot(third,(v)=>setState(()=>third=v!)),color(thirdColor,(v)=>setState(()=>thirdColor=v!))]),
        ],
        if(count>=4)...[
          TextField(controller:change3,keyboardType:const TextInputType.numberWithOptions(decimal:true),decoration:const InputDecoration(labelText:'Dritte Wechselhöhe (mm)'),onChanged:(_){setState((){});invalidate();}),
          Wrap(spacing:12,children:[const Text('Farbe 4'),slot(fourth,(v)=>setState(()=>fourth=v!)),color(fourthColor,(v)=>setState(()=>fourthColor=v!))]),
        ],
        OutlinedButton.icon(onPressed: suggestHeight, icon: const Icon(Icons.auto_awesome), label: const Text('Wechselhöhe vorschlagen')),
        const Text('Vorschlag anhand waagerechter Modellflächen. Bitte in der Vorschau kontrollieren.'),
        if (!valid) const Text('Wechselhöhe muss innerhalb des Modells auf einer Schichtgrenze liegen. Verschiedene ACE-Schächte und aufsteigende Wechselhöhen auswählen.'),
        if (valid) ...[
          Text('Schichten 1–$n: $firstColor · ab Schicht ${n+1}: $secondColor'),
          if(count>=3) Text('Ab Schicht ${(z2!/h!).round()+1}: $thirdColor'),
          if(count>=4) Text('Ab Schicht ${(z3!/h!).round()+1}: $fourthColor'),
          Text('${count-1} geplante Farbwechsel. Gilt bei gleichmäßiger Schichthöhe einschließlich erster Schicht.'),
          OutlinedButton.icon(icon: const Icon(Icons.copy), label: const Text('Slicer-Einstellungen kopieren'),
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: 'Schichthöhe: $h mm (auch erste Schicht)\nACE $first: $firstColor\nACE $second: $secondColor\nFarbwechsel nach Schicht $n bei $z mm, vor Schicht ${n+1}.\n${count>=3 ? 'ACE $third: $thirdColor ab $z2 mm\n' : ''}${count>=4 ? 'ACE $fourth: $fourthColor ab $z3 mm\n' : ''}Im Anycubic Slicer Next prüfen und einstellen.'));
              if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Einstellungen kopiert.')));
            }),
        ],
        OutlinedButton.icon(icon: const Icon(Icons.palette), label: const Text('Farbplan bestätigen und anzeigen'), onPressed: valid ? () { final palette = <String,int>{'Schwarz':0x222222,'Weiß':0xffffff,'Rot':0xe53935,'Blau':0x1976d2,'Grün':0x43a047,'Gelb':0xffd600,'Grau':0x999999,'Rosa':0xf48fb1}; widget.onPlan(LayerColorPlan(h!,slots,[palette[firstColor]!,palette[secondColor]!,if(count>=3) palette[thirdColor]!,if(count>=4) palette[fourthColor]!],[z!,if(count>=3) z2!,if(count>=4) z3!]),false); widget.onPreview((palette[firstColor]!, [(z!,palette[secondColor]!), if(count>=3) (z2!,palette[thirdColor]!), if(count>=4) (z3!,palette[fourthColor]!) ])); } : null),
        TextButton(onPressed: () => widget.onPreview(null), child: const Text('Normale Vorschau')),
        const Text('Planungshilfe: Farbwechsel muss im Slicer eingestellt werden. STL bleibt unverändert. Kein automatischer Mehrfarben-Export.'),
      ],
    ]);
  }
}
