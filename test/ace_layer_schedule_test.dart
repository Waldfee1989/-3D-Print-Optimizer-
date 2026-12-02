import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import '../lib/studio_project.dart';
import '../lib/ace_layer_schedule.dart';

void main(){
  final plan=LayerColorPlan(.2,[1,2],[0x222222,0xffffff],[3.4]);
  List<String> layers(int n)=>[for(var i=0;i<n;i++) ...[';LAYER:$i','G1 X10 Y10']];
  test('Lucie switches before physical layer 18',(){
    final changes=resolveAceGcodeChanges(layers(20),plan,firstLayerHeight:.2,layerHeight:.2);
    expect(changes.map((c)=>c.lineIndex),[0,34]);
    expect(changes.last.change.layerIndex,17);
    expect(changes.last.change.slot,2);
  });
  test('four slots retain order',(){
    final p=LayerColorPlan(.2,[4,2,1,3],[0,1,2,3],[.4,.8,1.2]);
    final changes=resolveAceGcodeChanges(layers(10),p,firstLayerHeight:.2,layerHeight:.2);
    expect(changes.map((c)=>c.change.slot),[4,2,1,3]);
    expect(changes.map((c)=>c.change.toolIndex),[3,1,0,2]);
    expect(changes.map((c)=>c.change.physicalLayer),[1,3,5,7]);
    expect(changes.map((c)=>c.change.layerIndex),[0,2,4,6]);
  });
  test('reject missing layers, raft, short print and mismatched first layer',(){
    for(final lines in [[';LAYER:0',';LAYER:2'],[';LAYER:-1',...layers(20)],layers(17)]){
      expect(()=>resolveAceGcodeChanges(lines,plan,firstLayerHeight:.2,layerHeight:.2),throwsFormatException);
    }
    expect(()=>resolveAceGcodeChanges(layers(20),plan,firstLayerHeight:.24,layerHeight:.2),throwsFormatException);
  });
  test('resolve lazily generated G-code lines',(){
    Iterable<String> generated() sync* {
      yield ';HEADER';
      for(var i=0;i<20;i++){
        yield ';LAYER:$i';
        yield 'G1 X10 Y10';
      }
    }
    final changes=resolveAceGcodeChanges(generated(),plan,firstLayerHeight:.2,layerHeight:.2);
    expect(changes.map((c)=>c.lineIndex),[1,35]);
    expect(changes.last.change.physicalLayer,18);
  });
  test('stream file without changing contents',() async {
    final dir=await Directory.systemTemp.createTemp('ace-test-');
    try {
      final file=File('${dir.path}/test.gcode');
      final original=[';HEADER',...layers(20)].join('\r\n');
      await file.writeAsString(original);
      final changes=await resolveAceGcodeFile(file,plan,firstLayerHeight:.2,layerHeight:.2);
      expect(changes.map((c)=>c.lineIndex),[1,35]);
      expect(await file.readAsString(),original);
      await file.writeAsString(';LAYER:0\n;LAYER:2');
      await expectLater(resolveAceGcodeFile(file,plan,firstLayerHeight:.2,layerHeight:.2),throwsFormatException);
    } finally {await dir.delete(recursive:true);}
  });
  test('color plan round trip',(){
    final restored=LayerColorPlan.fromJson(plan.toJson());
    expect(restored.slots,plan.slots);
    expect(restored.colors,plan.colors);
    expect(restored.heights,plan.heights);
    expect(restored.layerHeight,plan.layerHeight);
  });
}
