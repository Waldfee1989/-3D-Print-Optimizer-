import 'dart:convert';
import 'dart:io';
import 'studio_project.dart';

class AceLayerChange {
  const AceLayerChange(this.layerIndex,this.slot,this.height);
  final int layerIndex,slot;
  final double height;
  /// Human-readable layer number, starting at one.
  int get physicalLayer => layerIndex + 1;

  /// Zero-based tool index; not an executable machine command.
  int get toolIndex => slot - 1;
}

/// Cura layer markers are zero-based. ACE UI slots are one-based.
/// No machine commands are generated here.
List<AceLayerChange> aceLayerSchedule(LayerColorPlan plan,
    {required double firstLayerHeight,required double layerHeight,
    required int layerCount}) {
  if(!firstLayerHeight.isFinite || !layerHeight.isFinite ||
      (firstLayerHeight-plan.layerHeight).abs()>1e-6 ||
      (layerHeight-plan.layerHeight).abs()>1e-6 || layerCount<1) {
    throw const FormatException('Farbplan benötigt identische erste und reguläre Schichthöhen.');
  }
  final result=<AceLayerChange>[AceLayerChange(0,plan.slots.first,0)];
  for(var i=0;i<plan.heights.length;i++){
    final z=plan.heights[i], index=(plan.heights[i]/layerHeight).round();
    if(index<=0 || index>=layerCount) {
      throw const FormatException('Farbwechsel liegt außerhalb der Druckschichten.');
    }
    result.add(AceLayerChange(index,plan.slots[i+1],z));
  }
  return List.unmodifiable(result);
}

class AceGcodeChange {
  const AceGcodeChange(this.lineIndex,this.change);
  final int lineIndex;
  final AceLayerChange change;
}

/// Resolve insertion points only; never modify executable G-code.
List<AceGcodeChange> resolveAceGcodeChanges(Iterable<String> lines,LayerColorPlan plan,
    {required double firstLayerHeight,required double layerHeight}) {
  final markers=<int>[];
  var lineIndex=-1;
  final pattern=RegExp(r'^;LAYER:(-?[0-9]+)\s*$');
  for(final line in lines){
    lineIndex++;
    final match=pattern.firstMatch(line.trim());
    if(match==null)continue;
    final index=int.parse(match.group(1)!);
    if(index<0)throw const FormatException('Raft-Schichten werden für ACE noch nicht unterstützt.');
    if(index!=markers.length)throw const FormatException('G-Code-Schichten fehlen oder sind nicht eindeutig.');
    markers.add(lineIndex);
  }
  final schedule=aceLayerSchedule(plan,firstLayerHeight:firstLayerHeight,
      layerHeight:layerHeight,layerCount:markers.length);
  return List.unmodifiable([for(final change in schedule)
    AceGcodeChange(markers[change.layerIndex],change)]);
}

/// Read actual slicer output incrementally without modifying the file.
Future<List<AceGcodeChange>> resolveAceGcodeFile(File file,LayerColorPlan plan,
    {required double firstLayerHeight,required double layerHeight}) async {
  final markers=<String>[];
  final offsets=<int>[];
  var index=0;
  final pattern=RegExp(r'^;LAYER:(-?[0-9]+)\s*$');
  await for(final line in file.openRead().transform(utf8.decoder).transform(const LineSplitter())){
    if(pattern.hasMatch(line.trim())){
      markers.add(line);
      offsets.add(index);
    }
    index++;
  }
  final changes=resolveAceGcodeChanges(markers,plan,firstLayerHeight:firstLayerHeight,layerHeight:layerHeight);
  return List.unmodifiable([for(final entry in changes) AceGcodeChange(offsets[entry.lineIndex],entry.change)]);
}

/// Non-executable transition summary for planning purge requirements.
/// The first slot is initial loading, not a color change.
class AceTransition {
  const AceTransition(this.fromSlot,this.toSlot,this.layer,this.height);
  final int fromSlot,toSlot,layer;
  final double height;
}
List<AceTransition> aceTransitions(List<AceGcodeChange> changes) {
  return List.unmodifiable([
    for(var i=1;i<changes.length;i++)
      AceTransition(changes[i-1].change.slot,changes[i].change.slot,
        changes[i].change.physicalLayer,changes[i].change.height),
  ]);
}
