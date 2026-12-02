import 'studio_project.dart';

class AceLayerChange {
  const AceLayerChange(this.layerIndex,this.slot,this.height);
  final int layerIndex,slot;
  final double height;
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
