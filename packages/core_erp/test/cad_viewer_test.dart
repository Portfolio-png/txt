import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:archive/archive.dart';
import 'package:core_erp/core/media/cad_3d_viewer.dart';
import 'package:core_erp/core/media/cad_model.dart';
import 'package:core_erp/core/theme/soft_erp_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

Uint8List _buildBinaryStlCube({double size = 40}) {
  final tris = <List<List<double>>>[
    [
      [0, 0, size],
      [size, 0, size],
      [size, size, size],
    ],
    [
      [0, 0, size],
      [size, size, size],
      [0, size, size],
    ],
    [
      [0, 0, 0],
      [size, size, 0],
      [size, 0, 0],
    ],
    [
      [0, 0, 0],
      [0, size, 0],
      [size, size, 0],
    ],
  ];
  final data = ByteData(84 + tris.length * 50);
  data.setUint32(80, tris.length, Endian.little);
  var offset = 84;
  for (final tri in tris) {
    // normal (0, 0, 1)
    data.setFloat32(offset, 0, Endian.little);
    data.setFloat32(offset + 4, 0, Endian.little);
    data.setFloat32(offset + 8, 1, Endian.little);
    offset += 12;
    for (final v in tri) {
      data.setFloat32(offset, v[0], Endian.little);
      data.setFloat32(offset + 4, v[1], Endian.little);
      data.setFloat32(offset + 8, v[2], Endian.little);
      offset += 12;
    }
    data.setUint16(offset, 0, Endian.little);
    offset += 2;
  }
  return data.buffer.asUint8List();
}

// ── STEP fixtures ────────────────────────────────────────────────────────────
//
// Whole files, the way CAD systems write them: a header, the product a shape
// belongs to, the units it is drawn in, and the shape as a boundary
// representation (faces bounded by loops of edges that run between vertices).

/// AP214 as Open CASCADE (FreeCAD) writes it, in millimetres, statements
/// wrapped over several lines: a 60 × 40 × 10 plate with a Ø12 hole through
/// its middle.
const String _plateWithHoleAp214 = r"""
ISO-10303-21;
HEADER;
FILE_DESCRIPTION(('Open CASCADE Model'),'2;1');
FILE_NAME('plate.step','2026-12-10T10:15:00',('Author'),(
    'Open CASCADE'),'Open CASCADE STEP processor 7.6','FreeCAD','Unknown');
FILE_SCHEMA(('AUTOMOTIVE_DESIGN { 1 0 10303 214 1 1 1 1 }'));
ENDSEC;
DATA;
#1 = APPLICATION_CONTEXT('core data for automotive mechanical design processes');
#2 = APPLICATION_PROTOCOL_DEFINITION('international standard',
  'automotive_design',2000,#1);
#3 = ( LENGTH_UNIT() NAMED_UNIT(*) SI_UNIT(.MILLI.,.METRE.) );
#4 = ( NAMED_UNIT(*) PLANE_ANGLE_UNIT() SI_UNIT($,.RADIAN.) );
#5 = ( NAMED_UNIT(*) SI_UNIT($,.STERADIAN.) SOLID_ANGLE_UNIT() );
#6 = UNCERTAINTY_MEASURE_WITH_UNIT(LENGTH_MEASURE(1.E-07),#3,
  'distance_accuracy_value','confusion accuracy');
#7 = ( GEOMETRIC_REPRESENTATION_CONTEXT(3) GLOBAL_UNCERTAINTY_ASSIGNED_CONTEXT((#6)) GLOBAL_UNIT_ASSIGNED_CONTEXT((#3,#4,#5)) REPRESENTATION_CONTEXT('Context #1','3D Context with UNIT and UNCERTAINTY') );
#8 = CARTESIAN_POINT('',(0.,0.,0.));
#9 = VERTEX_POINT('',#8);
#10 = CARTESIAN_POINT('',(60.,0.,0.));
#11 = VERTEX_POINT('',#10);
#12 = CARTESIAN_POINT('',(60.,40.,0.));
#13 = VERTEX_POINT('',#12);
#14 = CARTESIAN_POINT('',(0.,40.,0.));
#15 = VERTEX_POINT('',#14);
#16 = CARTESIAN_POINT('',(0.,0.,10.));
#17 = VERTEX_POINT('',#16);
#18 = CARTESIAN_POINT('',(60.,0.,10.));
#19 = VERTEX_POINT('',#18);
#20 = CARTESIAN_POINT('',(60.,40.,10.));
#21 = VERTEX_POINT('',#20);
#22 = CARTESIAN_POINT('',(0.,40.,10.));
#23 = VERTEX_POINT('',#22);
#24 = DIRECTION('',(1.,0.,0.));
#25 = VECTOR('',#24,1.);
#26 = CARTESIAN_POINT('',(0.,0.,0.));
#27 = LINE('',#26,#25);
#28 = EDGE_CURVE('',#9,#11,#27,.T.);
#29 = DIRECTION('',(0.,1.,0.));
#30 = VECTOR('',#29,1.);
#31 = CARTESIAN_POINT('',(60.,0.,0.));
#32 = LINE('',#31,#30);
#33 = EDGE_CURVE('',#11,#13,#32,.T.);
#34 = DIRECTION('',(-1.,0.,0.));
#35 = VECTOR('',#34,1.);
#36 = CARTESIAN_POINT('',(60.,40.,0.));
#37 = LINE('',#36,#35);
#38 = EDGE_CURVE('',#13,#15,#37,.T.);
#39 = DIRECTION('',(0.,-1.,0.));
#40 = VECTOR('',#39,1.);
#41 = CARTESIAN_POINT('',(0.,40.,0.));
#42 = LINE('',#41,#40);
#43 = EDGE_CURVE('',#15,#9,#42,.T.);
#44 = DIRECTION('',(1.,0.,0.));
#45 = VECTOR('',#44,1.);
#46 = CARTESIAN_POINT('',(0.,0.,10.));
#47 = LINE('',#46,#45);
#48 = EDGE_CURVE('',#17,#19,#47,.T.);
#49 = DIRECTION('',(0.,1.,0.));
#50 = VECTOR('',#49,1.);
#51 = CARTESIAN_POINT('',(60.,0.,10.));
#52 = LINE('',#51,#50);
#53 = EDGE_CURVE('',#19,#21,#52,.T.);
#54 = DIRECTION('',(-1.,0.,0.));
#55 = VECTOR('',#54,1.);
#56 = CARTESIAN_POINT('',(60.,40.,10.));
#57 = LINE('',#56,#55);
#58 = EDGE_CURVE('',#21,#23,#57,.T.);
#59 = DIRECTION('',(0.,-1.,0.));
#60 = VECTOR('',#59,1.);
#61 = CARTESIAN_POINT('',(0.,40.,10.));
#62 = LINE('',#61,#60);
#63 = EDGE_CURVE('',#23,#17,#62,.T.);
#64 = DIRECTION('',(0.,0.,1.));
#65 = VECTOR('',#64,1.);
#66 = CARTESIAN_POINT('',(0.,0.,0.));
#67 = LINE('',#66,#65);
#68 = EDGE_CURVE('',#9,#17,#67,.T.);
#69 = DIRECTION('',(0.,0.,1.));
#70 = VECTOR('',#69,1.);
#71 = CARTESIAN_POINT('',(60.,0.,0.));
#72 = LINE('',#71,#70);
#73 = EDGE_CURVE('',#11,#19,#72,.T.);
#74 = DIRECTION('',(0.,0.,1.));
#75 = VECTOR('',#74,1.);
#76 = CARTESIAN_POINT('',(60.,40.,0.));
#77 = LINE('',#76,#75);
#78 = EDGE_CURVE('',#13,#21,#77,.T.);
#79 = DIRECTION('',(0.,0.,1.));
#80 = VECTOR('',#79,1.);
#81 = CARTESIAN_POINT('',(0.,40.,0.));
#82 = LINE('',#81,#80);
#83 = EDGE_CURVE('',#15,#23,#82,.T.);
#84 = CARTESIAN_POINT('',(36.,20.,0.));
#85 = VERTEX_POINT('',#84);
#86 = CARTESIAN_POINT('',(36.,20.,10.));
#87 = VERTEX_POINT('',#86);
#88 = CARTESIAN_POINT('',(30.,20.,0.));
#89 = DIRECTION('',(0.,0.,1.));
#90 = DIRECTION('',(1.,0.,0.));
#91 = AXIS2_PLACEMENT_3D('',#88,#89,#90);
#92 = CIRCLE('',#91,6.);
#93 = EDGE_CURVE('',#85,#85,#92,.T.);
#94 = CARTESIAN_POINT('',(30.,20.,10.));
#95 = DIRECTION('',(0.,0.,1.));
#96 = DIRECTION('',(1.,0.,0.));
#97 = AXIS2_PLACEMENT_3D('',#94,#95,#96);
#98 = CIRCLE('',#97,6.);
#99 = EDGE_CURVE('',#87,#87,#98,.T.);
#100 = DIRECTION('',(0.,0.,1.));
#101 = VECTOR('',#100,1.);
#102 = CARTESIAN_POINT('',(36.,20.,0.));
#103 = LINE('',#102,#101);
#104 = EDGE_CURVE('',#85,#87,#103,.T.);
#105 = CARTESIAN_POINT('',(30.,20.,0.));
#106 = DIRECTION('',(0.,0.,1.));
#107 = DIRECTION('',(1.,0.,0.));
#108 = AXIS2_PLACEMENT_3D('',#105,#106,#107);
#109 = CYLINDRICAL_SURFACE('',#108,6.);
#110 = ORIENTED_EDGE('',*,*,#93,.F.);
#111 = ORIENTED_EDGE('',*,*,#104,.T.);
#112 = ORIENTED_EDGE('',*,*,#99,.T.);
#113 = ORIENTED_EDGE('',*,*,#104,.F.);
#114 = EDGE_LOOP('',(#110,#111,#112,#113));
#115 = FACE_OUTER_BOUND('',#114,.T.);
#116 = ADVANCED_FACE('',(#115),#109,.F.);
#117 = CARTESIAN_POINT('',(0.,0.,10.));
#118 = DIRECTION('',(0.,0.,1.));
#119 = DIRECTION('',(1.,0.,0.));
#120 = AXIS2_PLACEMENT_3D('',#117,#118,#119);
#121 = PLANE('',#120);
#122 = ORIENTED_EDGE('',*,*,#48,.T.);
#123 = ORIENTED_EDGE('',*,*,#53,.T.);
#124 = ORIENTED_EDGE('',*,*,#58,.T.);
#125 = ORIENTED_EDGE('',*,*,#63,.T.);
#126 = EDGE_LOOP('',(#122,#123,#124,#125));
#127 = FACE_OUTER_BOUND('',#126,.T.);
#128 = ORIENTED_EDGE('',*,*,#99,.F.);
#129 = EDGE_LOOP('',(#128));
#130 = FACE_BOUND('',#129,.T.);
#131 = ADVANCED_FACE('',(#127,#130),#121,.T.);
#132 = CARTESIAN_POINT('',(0.,0.,0.));
#133 = DIRECTION('',(0.,0.,1.));
#134 = DIRECTION('',(1.,0.,0.));
#135 = AXIS2_PLACEMENT_3D('',#132,#133,#134);
#136 = PLANE('',#135);
#137 = ORIENTED_EDGE('',*,*,#43,.F.);
#138 = ORIENTED_EDGE('',*,*,#38,.F.);
#139 = ORIENTED_EDGE('',*,*,#33,.F.);
#140 = ORIENTED_EDGE('',*,*,#28,.F.);
#141 = EDGE_LOOP('',(#137,#138,#139,#140));
#142 = FACE_OUTER_BOUND('',#141,.T.);
#143 = ORIENTED_EDGE('',*,*,#93,.T.);
#144 = EDGE_LOOP('',(#143));
#145 = FACE_BOUND('',#144,.T.);
#146 = ADVANCED_FACE('',(#142,#145),#136,.F.);
#147 = CARTESIAN_POINT('',(0.,0.,0.));
#148 = DIRECTION('',(0.,-1.,0.));
#149 = DIRECTION('',(1.,0.,0.));
#150 = AXIS2_PLACEMENT_3D('',#147,#148,#149);
#151 = PLANE('',#150);
#152 = ORIENTED_EDGE('',*,*,#28,.T.);
#153 = ORIENTED_EDGE('',*,*,#73,.T.);
#154 = ORIENTED_EDGE('',*,*,#48,.F.);
#155 = ORIENTED_EDGE('',*,*,#68,.F.);
#156 = EDGE_LOOP('',(#152,#153,#154,#155));
#157 = FACE_OUTER_BOUND('',#156,.T.);
#158 = ADVANCED_FACE('',(#157),#151,.T.);
#159 = CARTESIAN_POINT('',(60.,0.,0.));
#160 = DIRECTION('',(1.,0.,0.));
#161 = DIRECTION('',(0.,1.,0.));
#162 = AXIS2_PLACEMENT_3D('',#159,#160,#161);
#163 = PLANE('',#162);
#164 = ORIENTED_EDGE('',*,*,#33,.T.);
#165 = ORIENTED_EDGE('',*,*,#78,.T.);
#166 = ORIENTED_EDGE('',*,*,#53,.F.);
#167 = ORIENTED_EDGE('',*,*,#73,.F.);
#168 = EDGE_LOOP('',(#164,#165,#166,#167));
#169 = FACE_OUTER_BOUND('',#168,.T.);
#170 = ADVANCED_FACE('',(#169),#163,.T.);
#171 = CARTESIAN_POINT('',(60.,40.,0.));
#172 = DIRECTION('',(0.,1.,0.));
#173 = DIRECTION('',(-1.,0.,0.));
#174 = AXIS2_PLACEMENT_3D('',#171,#172,#173);
#175 = PLANE('',#174);
#176 = ORIENTED_EDGE('',*,*,#38,.T.);
#177 = ORIENTED_EDGE('',*,*,#83,.T.);
#178 = ORIENTED_EDGE('',*,*,#58,.F.);
#179 = ORIENTED_EDGE('',*,*,#78,.F.);
#180 = EDGE_LOOP('',(#176,#177,#178,#179));
#181 = FACE_OUTER_BOUND('',#180,.T.);
#182 = ADVANCED_FACE('',(#181),#175,.T.);
#183 = CARTESIAN_POINT('',(0.,40.,0.));
#184 = DIRECTION('',(-1.,0.,0.));
#185 = DIRECTION('',(0.,-1.,0.));
#186 = AXIS2_PLACEMENT_3D('',#183,#184,#185);
#187 = PLANE('',#186);
#188 = ORIENTED_EDGE('',*,*,#43,.T.);
#189 = ORIENTED_EDGE('',*,*,#68,.T.);
#190 = ORIENTED_EDGE('',*,*,#63,.F.);
#191 = ORIENTED_EDGE('',*,*,#83,.F.);
#192 = EDGE_LOOP('',(#188,#189,#190,#191));
#193 = FACE_OUTER_BOUND('',#192,.T.);
#194 = ADVANCED_FACE('',(#193),#187,.T.);
#195 = CLOSED_SHELL('',(#116,#131,#146,#158,#170,#182,#194));
#196 = MANIFOLD_SOLID_BREP('Plate',#195);
#197 = CARTESIAN_POINT('',(0.,0.,0.));
#198 = DIRECTION('',(0.,0.,1.));
#199 = DIRECTION('',(1.,0.,0.));
#200 = AXIS2_PLACEMENT_3D('',#197,#198,#199);
#201 = ADVANCED_BREP_SHAPE_REPRESENTATION('',(#200,#196),#7);
#202 = PRODUCT_CONTEXT('',#1,'mechanical');
#203 = PRODUCT('Plate','Plate','',(#202));
#204 = PRODUCT_DEFINITION_FORMATION('','',#203);
#205 = PRODUCT_DEFINITION_CONTEXT('part definition',#1,'design');
#206 = PRODUCT_DEFINITION('design','',#204,#205);
#207 = PRODUCT_DEFINITION_SHAPE('','',#206);
#208 = SHAPE_DEFINITION_REPRESENTATION(#207,#201);
ENDSEC;
END-ISO-10303-21;
""";

/// AP203 as Pro/ENGINEER writes it, one statement to a line, numbers with
/// exponents, the product ahead of the geometry it refers to, and drawn in
/// INCHES: a round bar Ø1 × 2 long. The bar is turned 0.3 rad about its axis,
/// so that no corner of its outline falls where the bar is widest.
const String _roundBarAp203Inch = r"""
ISO-10303-21;
HEADER;
FILE_DESCRIPTION((''),'2;1');
FILE_NAME('ROUND_BAR','2026-12-10T10:20:00',('designer'),('shop'),'PRO/ENGINEER BY PARAMETRIC TECHNOLOGY CORPORATION, 2011010','PRO/ENGINEER BY PARAMETRIC TECHNOLOGY CORPORATION, 2011010','');
FILE_SCHEMA(('CONFIG_CONTROL_DESIGN'));
ENDSEC;
DATA;
#1=APPLICATION_CONTEXT('configuration controlled 3d designs of mechanical parts and assemblies');
#2=APPLICATION_PROTOCOL_DEFINITION('international standard','config_control_design',1994,#1);
#3=DESIGN_CONTEXT('',#1,'design');
#4=MECHANICAL_CONTEXT('',#1,'mechanical');
#5=PRODUCT('ROUND_BAR','ROUND_BAR','NOT SPECIFIED',(#4));
#6=PRODUCT_DEFINITION_FORMATION_WITH_SPECIFIED_SOURCE('1','LAST_VERSION',#5,.MADE.);
#7=PRODUCT_DEFINITION('design','example product_definition',#6,#3);
#8=PRODUCT_DEFINITION_SHAPE('','SHAPE FOR ROUND_BAR.',#7);
#9=SHAPE_DEFINITION_REPRESENTATION(#8,#10);
#10=ADVANCED_BREP_SHAPE_REPRESENTATION('',(#72),#18);
#11=(LENGTH_UNIT()NAMED_UNIT(*)SI_UNIT(.MILLI.,.METRE.));
#12=LENGTH_MEASURE_WITH_UNIT(LENGTH_MEASURE(2.54E+01),#11);
#13=DIMENSIONAL_EXPONENTS(1.E+00,0.E+00,0.E+00,0.E+00,0.E+00,0.E+00,0.E+00);
#14=(CONVERSION_BASED_UNIT('INCH',#12)LENGTH_UNIT()NAMED_UNIT(#13));
#15=(NAMED_UNIT(*)PLANE_ANGLE_UNIT()SI_UNIT($,.RADIAN.));
#16=(NAMED_UNIT(*)SI_UNIT($,.STERADIAN.)SOLID_ANGLE_UNIT());
#17=UNCERTAINTY_MEASURE_WITH_UNIT(LENGTH_MEASURE(3.9E-04),#14,'closure','Maximum model space distance between geometric entities at asserted connectivities');
#18=(GEOMETRIC_REPRESENTATION_CONTEXT(3)GLOBAL_UNCERTAINTY_ASSIGNED_CONTEXT((#17))GLOBAL_UNIT_ASSIGNED_CONTEXT((#14,#15,#16))REPRESENTATION_CONTEXT('ID1','3'));
#20=CARTESIAN_POINT('',(4.776682445628E-01,1.477601033307E-01,0.E+00));
#21=VERTEX_POINT('',#20);
#22=CARTESIAN_POINT('',(4.776682445628E-01,1.477601033307E-01,2.E+00));
#23=VERTEX_POINT('',#22);
#24=CARTESIAN_POINT('',(0.E+00,0.E+00,0.E+00));
#25=DIRECTION('',(0.E+00,0.E+00,1.E+00));
#26=DIRECTION('',(9.553364891256E-01,2.955202066613E-01,0.E+00));
#27=AXIS2_PLACEMENT_3D('',#24,#25,#26);
#28=CIRCLE('',#27,5.E-01);
#29=EDGE_CURVE('',#21,#21,#28,.T.);
#30=CARTESIAN_POINT('',(0.E+00,0.E+00,2.E+00));
#31=DIRECTION('',(0.E+00,0.E+00,1.E+00));
#32=DIRECTION('',(9.553364891256E-01,2.955202066613E-01,0.E+00));
#33=AXIS2_PLACEMENT_3D('',#30,#31,#32);
#34=CIRCLE('',#33,5.E-01);
#35=EDGE_CURVE('',#23,#23,#34,.T.);
#36=DIRECTION('',(0.E+00,0.E+00,1.E+00));
#37=VECTOR('',#36,1.E+00);
#38=CARTESIAN_POINT('',(4.776682445628E-01,1.477601033307E-01,0.E+00));
#39=LINE('',#38,#37);
#40=EDGE_CURVE('',#21,#23,#39,.T.);
#41=CARTESIAN_POINT('',(0.E+00,0.E+00,0.E+00));
#42=DIRECTION('',(0.E+00,0.E+00,1.E+00));
#43=DIRECTION('',(9.553364891256E-01,2.955202066613E-01,0.E+00));
#44=AXIS2_PLACEMENT_3D('',#41,#42,#43);
#45=CYLINDRICAL_SURFACE('',#44,5.E-01);
#46=ORIENTED_EDGE('',*,*,#29,.T.);
#47=ORIENTED_EDGE('',*,*,#40,.T.);
#48=ORIENTED_EDGE('',*,*,#35,.F.);
#49=ORIENTED_EDGE('',*,*,#40,.F.);
#50=EDGE_LOOP('',(#46,#47,#48,#49));
#51=FACE_OUTER_BOUND('',#50,.T.);
#52=ADVANCED_FACE('',(#51),#45,.T.);
#53=CARTESIAN_POINT('',(0.E+00,0.E+00,2.E+00));
#54=DIRECTION('',(0.E+00,0.E+00,1.E+00));
#55=DIRECTION('',(9.553364891256E-01,2.955202066613E-01,0.E+00));
#56=AXIS2_PLACEMENT_3D('',#53,#54,#55);
#57=PLANE('',#56);
#58=ORIENTED_EDGE('',*,*,#35,.T.);
#59=EDGE_LOOP('',(#58));
#60=FACE_OUTER_BOUND('',#59,.T.);
#61=ADVANCED_FACE('',(#60),#57,.T.);
#62=CARTESIAN_POINT('',(0.E+00,0.E+00,0.E+00));
#63=DIRECTION('',(0.E+00,0.E+00,1.E+00));
#64=DIRECTION('',(9.553364891256E-01,2.955202066613E-01,0.E+00));
#65=AXIS2_PLACEMENT_3D('',#62,#63,#64);
#66=PLANE('',#65);
#67=ORIENTED_EDGE('',*,*,#29,.F.);
#68=EDGE_LOOP('',(#67));
#69=FACE_OUTER_BOUND('',#68,.T.);
#70=ADVANCED_FACE('',(#69),#66,.F.);
#71=CLOSED_SHELL('',(#52,#61,#70));
#72=MANIFOLD_SOLID_BREP('Bar',#71);
ENDSEC;
END-ISO-10303-21;
""";

/// AP214 assembly: one pin (Ø10 × 30, along its own Z) placed twice in a
/// fixture. The first stands at the origin; the second is laid along X at
/// (40, 0, 5).
const String _twoPinsAp214 = r"""
ISO-10303-21;
HEADER;
FILE_DESCRIPTION(('Open CASCADE Model'),'2;1');
FILE_NAME('fixture.step','2026-12-10T10:15:00',('Author'),(
    'Open CASCADE'),'Open CASCADE STEP processor 7.6','FreeCAD','Unknown');
FILE_SCHEMA(('AUTOMOTIVE_DESIGN { 1 0 10303 214 1 1 1 1 }'));
ENDSEC;
DATA;
#1 = APPLICATION_CONTEXT('core data for automotive mechanical design processes');
#2 = APPLICATION_PROTOCOL_DEFINITION('international standard',
  'automotive_design',2000,#1);
#3 = ( LENGTH_UNIT() NAMED_UNIT(*) SI_UNIT(.MILLI.,.METRE.) );
#4 = ( NAMED_UNIT(*) PLANE_ANGLE_UNIT() SI_UNIT($,.RADIAN.) );
#5 = ( NAMED_UNIT(*) SI_UNIT($,.STERADIAN.) SOLID_ANGLE_UNIT() );
#6 = UNCERTAINTY_MEASURE_WITH_UNIT(LENGTH_MEASURE(1.E-07),#3,
  'distance_accuracy_value','confusion accuracy');
#7 = ( GEOMETRIC_REPRESENTATION_CONTEXT(3) GLOBAL_UNCERTAINTY_ASSIGNED_CONTEXT((#6)) GLOBAL_UNIT_ASSIGNED_CONTEXT((#3,#4,#5)) REPRESENTATION_CONTEXT('Context #1','3D Context with UNIT and UNCERTAINTY') );
#8 = CARTESIAN_POINT('',(0.,0.,0.));
#9 = DIRECTION('',(0.,0.,1.));
#10 = DIRECTION('',(1.,0.,0.));
#11 = AXIS2_PLACEMENT_3D('',#8,#9,#10);
#12 = CARTESIAN_POINT('',(0.,0.,0.));
#13 = DIRECTION('',(0.,0.,1.));
#14 = DIRECTION('',(1.,0.,0.));
#15 = AXIS2_PLACEMENT_3D('',#12,#13,#14);
#16 = CARTESIAN_POINT('',(40.,0.,5.));
#17 = DIRECTION('',(1.,0.,0.));
#18 = DIRECTION('',(0.,0.,-1.));
#19 = AXIS2_PLACEMENT_3D('',#16,#17,#18);
#20 = SHAPE_REPRESENTATION('',(#11,#15,#19),#7);
#21 = PRODUCT_CONTEXT('',#1,'mechanical');
#22 = PRODUCT('Fixture','Fixture','',(#21));
#23 = PRODUCT_DEFINITION_FORMATION('','',#22);
#24 = PRODUCT_DEFINITION_CONTEXT('part definition',#1,'design');
#25 = PRODUCT_DEFINITION('design','',#23,#24);
#26 = PRODUCT_DEFINITION_SHAPE('','',#25);
#27 = SHAPE_DEFINITION_REPRESENTATION(#26,#20);
#28 = CARTESIAN_POINT('',(0.,0.,0.));
#29 = DIRECTION('',(0.,0.,1.));
#30 = DIRECTION('',(1.,0.,0.));
#31 = AXIS2_PLACEMENT_3D('',#28,#29,#30);
#32 = SHAPE_REPRESENTATION('',(#31),#7);
#33 = PRODUCT_CONTEXT('',#1,'mechanical');
#34 = PRODUCT('Pin','Pin','',(#33));
#35 = PRODUCT_DEFINITION_FORMATION('','',#34);
#36 = PRODUCT_DEFINITION_CONTEXT('part definition',#1,'design');
#37 = PRODUCT_DEFINITION('design','',#35,#36);
#38 = PRODUCT_DEFINITION_SHAPE('','',#37);
#39 = SHAPE_DEFINITION_REPRESENTATION(#38,#32);
#40 = CARTESIAN_POINT('',(5.,0.,0.));
#41 = VERTEX_POINT('',#40);
#42 = CARTESIAN_POINT('',(5.,0.,30.));
#43 = VERTEX_POINT('',#42);
#44 = CARTESIAN_POINT('',(0.,0.,0.));
#45 = DIRECTION('',(0.,0.,1.));
#46 = DIRECTION('',(1.,0.,0.));
#47 = AXIS2_PLACEMENT_3D('',#44,#45,#46);
#48 = CIRCLE('',#47,5.);
#49 = EDGE_CURVE('',#41,#41,#48,.T.);
#50 = CARTESIAN_POINT('',(0.,0.,30.));
#51 = DIRECTION('',(0.,0.,1.));
#52 = DIRECTION('',(1.,0.,0.));
#53 = AXIS2_PLACEMENT_3D('',#50,#51,#52);
#54 = CIRCLE('',#53,5.);
#55 = EDGE_CURVE('',#43,#43,#54,.T.);
#56 = DIRECTION('',(0.,0.,1.));
#57 = VECTOR('',#56,1.);
#58 = CARTESIAN_POINT('',(5.,0.,0.));
#59 = LINE('',#58,#57);
#60 = EDGE_CURVE('',#41,#43,#59,.T.);
#61 = CARTESIAN_POINT('',(0.,0.,0.));
#62 = DIRECTION('',(0.,0.,1.));
#63 = DIRECTION('',(1.,0.,0.));
#64 = AXIS2_PLACEMENT_3D('',#61,#62,#63);
#65 = CYLINDRICAL_SURFACE('',#64,5.);
#66 = ORIENTED_EDGE('',*,*,#49,.T.);
#67 = ORIENTED_EDGE('',*,*,#60,.T.);
#68 = ORIENTED_EDGE('',*,*,#55,.F.);
#69 = ORIENTED_EDGE('',*,*,#60,.F.);
#70 = EDGE_LOOP('',(#66,#67,#68,#69));
#71 = FACE_OUTER_BOUND('',#70,.T.);
#72 = ADVANCED_FACE('',(#71),#65,.T.);
#73 = CARTESIAN_POINT('',(0.,0.,30.));
#74 = DIRECTION('',(0.,0.,1.));
#75 = DIRECTION('',(1.,0.,0.));
#76 = AXIS2_PLACEMENT_3D('',#73,#74,#75);
#77 = PLANE('',#76);
#78 = ORIENTED_EDGE('',*,*,#55,.T.);
#79 = EDGE_LOOP('',(#78));
#80 = FACE_OUTER_BOUND('',#79,.T.);
#81 = ADVANCED_FACE('',(#80),#77,.T.);
#82 = CARTESIAN_POINT('',(0.,0.,0.));
#83 = DIRECTION('',(0.,0.,1.));
#84 = DIRECTION('',(1.,0.,0.));
#85 = AXIS2_PLACEMENT_3D('',#82,#83,#84);
#86 = PLANE('',#85);
#87 = ORIENTED_EDGE('',*,*,#49,.F.);
#88 = EDGE_LOOP('',(#87));
#89 = FACE_OUTER_BOUND('',#88,.T.);
#90 = ADVANCED_FACE('',(#89),#86,.F.);
#91 = CLOSED_SHELL('',(#72,#81,#90));
#92 = MANIFOLD_SOLID_BREP('Bar',#91);
#93 = CARTESIAN_POINT('',(0.,0.,0.));
#94 = DIRECTION('',(0.,0.,1.));
#95 = DIRECTION('',(1.,0.,0.));
#96 = AXIS2_PLACEMENT_3D('',#93,#94,#95);
#97 = ADVANCED_BREP_SHAPE_REPRESENTATION('',(#96,#92),#7);
#98 = SHAPE_REPRESENTATION_RELATIONSHIP('','',#32,#97);
#99 = ITEM_DEFINED_TRANSFORMATION('','',#31,#15);
#100 = ( REPRESENTATION_RELATIONSHIP('','',#32,
  #20) REPRESENTATION_RELATIONSHIP_WITH_TRANSFORMATION(#99) SHAPE_REPRESENTATION_RELATIONSHIP() );
#101 = NEXT_ASSEMBLY_USAGE_OCCURRENCE('1','Pin','',#25,#37,$);
#102 = PRODUCT_DEFINITION_SHAPE('Placement','Placement of an item',
  #101);
#103 = CONTEXT_DEPENDENT_SHAPE_REPRESENTATION(#100,#102);
#104 = ITEM_DEFINED_TRANSFORMATION('','',#31,#19);
#105 = ( REPRESENTATION_RELATIONSHIP('','',#32,
  #20) REPRESENTATION_RELATIONSHIP_WITH_TRANSFORMATION(#104) SHAPE_REPRESENTATION_RELATIONSHIP() );
#106 = NEXT_ASSEMBLY_USAGE_OCCURRENCE('2','Pin','',#25,#37,$);
#107 = PRODUCT_DEFINITION_SHAPE('Placement','Placement of an item',
  #106);
#108 = CONTEXT_DEPENDENT_SHAPE_REPRESENTATION(#105,#107);
ENDSEC;
END-ISO-10303-21;
""";

/// Everything a statement is allowed to look like: comments holding
/// semicolons and whole statements, strings holding semicolons, brackets,
/// doubled quotes and section keywords, a statement over three lines, two
/// statements on one line. A 30 × 40 right-angled gusset, with no product
/// around it.
const String _gussetAwkwardSyntax = r"""
ISO-10303-21;
HEADER;
/* a comment with a ; in it, and what looks like a point:
   #90=CARTESIAN_POINT('',(900.,900.,900.)); */
FILE_DESCRIPTION(('it''s; a (tricky) name','ENDSEC;','DATA;'),'2;1');
FILE_NAME('gusset;v2.stp','2026-12-10T09:00:00',(''),(''),'','','');
FILE_SCHEMA(('AUTOMOTIVE_DESIGN'));
ENDSEC;
DATA;
#1 = CARTESIAN_POINT ( 'A;B' ,
   ( 0.0 , 0.0 ,
     0.0 ) ) ;
#2=CARTESIAN_POINT('it''s (here)',(3.0E1,0.,
0.));#3=CARTESIAN_POINT('',(0.,+4.0E+1,0.)); /* two statements on one line */
#4=VERTEX_POINT('',#1);
#5=VERTEX_POINT('',#2);
#6=VERTEX_POINT('',#3);
/* an entity that is commented out must not count:
#7=VERTEX_POINT('',#90);
*/
#10=DIRECTION('',(1.,0.,0.));
#11=DIRECTION('',(-0.6,0.8,0.));
#12=DIRECTION('',(0.,-1.,0.));
#13=VECTOR('',#10,1.);
#14=VECTOR('',#11,1.);
#15=VECTOR('',#12,1.);
#16=LINE('',#1,#13);
#17=LINE('',#2,#14);
#18=LINE('',#3,#15);
#19=EDGE_CURVE('',#4,#5,#16,.T.);
#20=EDGE_CURVE('',#5,#6,
  #17,
  .T.);
#21=EDGE_CURVE('',#6,#4,#18,.T.);
#22=ORIENTED_EDGE('',*,*,#19,.T.);
#23=ORIENTED_EDGE('',*,*,#20,.T.);
#24=ORIENTED_EDGE('',*,*,#21,.T.);
#25=EDGE_LOOP('',(#22,
  #23,#24));
#26=FACE_OUTER_BOUND('',#25,.T.);
#27=DIRECTION('',(0.,0.,1.));
#28=AXIS2_PLACEMENT_3D('',#1,#27,#10);
#29=PLANE('',#28);
#30=ADVANCED_FACE('gusset',(#26),#29,.T.);
#31=OPEN_SHELL('',(#30));
#32=SHELL_BASED_SURFACE_MODEL('',(#31));
ENDSEC;
END-ISO-10303-21;
""";

/// A flat cam with one straight edge and one cubic B-spline edge that turns
/// half way round: x(t) = 30·t²·(3 − 2t), y(t) = 60·t·(1 − t).
const String _camWithSplineEdge = r"""
ISO-10303-21;
HEADER;
FILE_DESCRIPTION(('cam plate'),'2;1');
FILE_NAME('cam.stp','2026-12-10T09:30:00',(''),(''),'','','');
FILE_SCHEMA(('CONFIG_CONTROL_DESIGN'));
ENDSEC;
DATA;
#1=CARTESIAN_POINT('',(0.,0.,0.));
#2=CARTESIAN_POINT('',(0.,20.,0.));
#3=CARTESIAN_POINT('',(30.,20.,0.));
#4=CARTESIAN_POINT('',(30.,0.,0.));
#5=B_SPLINE_CURVE_WITH_KNOTS('',3,(#1,#2,#3,#4),.UNSPECIFIED.,.F.,.F.,
  (4,4),(0.,1.),.UNSPECIFIED.);
#6=VERTEX_POINT('',#1);
#7=VERTEX_POINT('',#4);
#8=EDGE_CURVE('',#6,#7,#5,.T.);
#9=DIRECTION('',(-1.,0.,0.));
#10=VECTOR('',#9,1.);
#11=LINE('',#4,#10);
#12=EDGE_CURVE('',#7,#6,#11,.T.);
#13=ORIENTED_EDGE('',*,*,#8,.T.);
#14=ORIENTED_EDGE('',*,*,#12,.T.);
#15=EDGE_LOOP('',(#13,#14));
#16=FACE_OUTER_BOUND('',#15,.T.);
#17=DIRECTION('',(0.,0.,-1.));
#18=DIRECTION('',(1.,0.,0.));
#19=AXIS2_PLACEMENT_3D('',#1,#17,#18);
#20=PLANE('',#19);
#21=ADVANCED_FACE('',(#16),#20,.T.);
#22=OPEN_SHELL('',(#21));
#23=SHELL_BASED_SURFACE_MODEL('',(#22));
ENDSEC;
END-ISO-10303-21;
""";

/// Points and nothing joining them, each written over several lines.
const String _pointsOnly = r"""
ISO-10303-21;
HEADER;
FILE_DESCRIPTION(('points only'),'2;1');
ENDSEC;
DATA;
#1 = CARTESIAN_POINT ( 'NONE',
  ( -12.5, 0.0,
    3.0 ) ) ;
#2 = CARTESIAN_POINT('',(1.25E+1,
 40.,-3.));
#3 = CARTESIAN_POINT('',(700.,700.)); /* a point of a 2D curve: not in space */
ENDSEC;
END-ISO-10303-21;
""";

/// A cone frustum, Ø20 at the bottom, Ø12 at the top, 8 high, with its slanted
/// face stated as [lateral]: entity #20.
String _frustum(String lateral) =>
    r"""
ISO-10303-21;
HEADER;
FILE_DESCRIPTION(('frustum'),'2;1');
FILE_SCHEMA(('AUTOMOTIVE_DESIGN'));
ENDSEC;
DATA;
#1=CARTESIAN_POINT('',(0.,0.,0.));
#2=DIRECTION('',(0.,0.,1.));
#3=DIRECTION('',(1.,0.,0.));
#4=AXIS2_PLACEMENT_3D('',#1,#2,#3);
#5=CARTESIAN_POINT('',(0.,0.,8.));
#6=AXIS2_PLACEMENT_3D('',#5,#2,#3);
#7=CIRCLE('',#4,10.);
#8=CIRCLE('',#6,6.);
#9=CARTESIAN_POINT('',(10.,0.,0.));
#10=CARTESIAN_POINT('',(6.,0.,8.));
#11=VERTEX_POINT('',#9);
#12=VERTEX_POINT('',#10);
#13=EDGE_CURVE('',#11,#11,#7,.T.);
#14=EDGE_CURVE('',#12,#12,#8,.T.);
#15=DIRECTION('',(-0.4472135955,0.,0.894427191));
#16=VECTOR('',#15,1.);
#17=LINE('',#9,#16);
#18=EDGE_CURVE('',#11,#12,#17,.T.);
#19=AXIS1_PLACEMENT('',#1,#2);
""" +
    lateral +
    r"""
#21=ORIENTED_EDGE('',*,*,#13,.T.);
#22=ORIENTED_EDGE('',*,*,#18,.T.);
#23=ORIENTED_EDGE('',*,*,#14,.F.);
#24=ORIENTED_EDGE('',*,*,#18,.F.);
#25=EDGE_LOOP('',(#21,#22,#23,#24));
#26=FACE_OUTER_BOUND('',#25,.T.);
#27=ADVANCED_FACE('',(#26),#20,.T.);
#28=PLANE('',#4);
#29=ORIENTED_EDGE('',*,*,#13,.F.);
#30=EDGE_LOOP('',(#29));
#31=FACE_OUTER_BOUND('',#30,.T.);
#32=ADVANCED_FACE('',(#31),#28,.F.);
#33=PLANE('',#6);
#34=ORIENTED_EDGE('',*,*,#14,.T.);
#35=EDGE_LOOP('',(#34));
#36=FACE_OUTER_BOUND('',#35,.T.);
#37=ADVANCED_FACE('',(#36),#33,.T.);
#38=CLOSED_SHELL('',(#27,#32,#37));
#39=MANIFOLD_SOLID_BREP('',#38);
ENDSEC;
END-ISO-10303-21;
""";

/// A sheet [thick] mm thick with [nx] × [ny] round holes of radius [r] on a
/// grid of [pitch] mm: a closed shell of ADVANCED_FACEs, each hole a
/// cylindrical face and a circular bound in the top and in the bottom face.
/// Large ones are what a perforated sheet or a tube plate looks like.
String _perforatedSheet(
  int nx,
  int ny, {
  double pitch = 10,
  double r = 3,
  double thick = 4,
}) {
  final out = StringBuffer(
    "ISO-10303-21;\nHEADER;\nFILE_DESCRIPTION(('perforated sheet'),'2;1');\n"
    "FILE_SCHEMA(('AUTOMOTIVE_DESIGN { 1 0 10303 214 1 1 1 1 }'));\n"
    'ENDSEC;\nDATA;\n',
  );
  var n = 0;
  int add(String text) {
    n++;
    out.writeln('#$n=$text;');
    return n;
  }

  String refs(Iterable<int> ids) => ids.map((id) => '#$id').join(',');
  String flag(bool same) => same ? '.T.' : '.F.';
  int point(double x, double y, double z) =>
      add("CARTESIAN_POINT('',($x,$y,$z))");
  int direction(double x, double y, double z) =>
      add("DIRECTION('',($x,$y,$z))");
  final up = direction(0, 0, 1);
  final right = direction(1, 0, 0);
  int frame(double x, double y, double z, {int? axis, int? ref}) {
    final origin = point(x, y, z);
    return add(
      "AXIS2_PLACEMENT_3D('',#$origin,#${axis ?? up},#${ref ?? right})",
    );
  }

  int vertex(List<double> p) {
    final at = point(p[0], p[1], p[2]);
    return add("VERTEX_POINT('',#$at)");
  }

  int line(int v1, List<double> p, int v2, List<double> q) {
    final d = <double>[q[0] - p[0], q[1] - p[1], q[2] - p[2]];
    final length = math.sqrt(d[0] * d[0] + d[1] * d[1] + d[2] * d[2]);
    final along = direction(d[0] / length, d[1] / length, d[2] / length);
    final vector = add("VECTOR('',#$along,1.)");
    final from = point(p[0], p[1], p[2]);
    final curve = add("LINE('',#$from,#$vector)");
    return add("EDGE_CURVE('',#$v1,#$v2,#$curve,.T.)");
  }

  int circle(int v, double x, double y, double z) {
    final curve = add("CIRCLE('',#${frame(x, y, z)},$r)");
    return add("EDGE_CURVE('',#$v,#$v,#$curve,.T.)");
  }

  int oriented(int edge, bool same) =>
      add("ORIENTED_EDGE('',*,*,#$edge,${flag(same)})");
  int bound(List<int> edges, {bool outer = false}) {
    final loop = add("EDGE_LOOP('',(${refs(edges)}))");
    return add("${outer ? 'FACE_OUTER_BOUND' : 'FACE_BOUND'}('',#$loop,.T.)");
  }

  int face(List<int> bounds, int surface, bool same) =>
      add("ADVANCED_FACE('',(${refs(bounds)}),#$surface,${flag(same)})");

  final w = nx * pitch;
  final h = ny * pitch;
  final corners = <List<double>>[
    <double>[0, 0],
    <double>[w, 0],
    <double>[w, h],
    <double>[0, h],
  ];
  List<double> at(int i, double z) => <double>[
    corners[i % 4][0],
    corners[i % 4][1],
    z,
  ];
  final low = <int>[for (var i = 0; i < 4; i++) vertex(at(i, 0))];
  final high = <int>[for (var i = 0; i < 4; i++) vertex(at(i, thick))];
  final bottom = <int>[
    for (var i = 0; i < 4; i++)
      line(low[i], at(i, 0), low[(i + 1) % 4], at(i + 1, 0)),
  ];
  final top = <int>[
    for (var i = 0; i < 4; i++)
      line(high[i], at(i, thick), high[(i + 1) % 4], at(i + 1, thick)),
  ];
  final posts = <int>[
    for (var i = 0; i < 4; i++) line(low[i], at(i, 0), high[i], at(i, thick)),
  ];

  final faces = <int>[];
  final topBounds = <int>[
    bound(<int>[for (final e in top) oriented(e, true)], outer: true),
  ];
  final bottomBounds = <int>[
    bound(<int>[
      for (final e in bottom.reversed) oriented(e, false),
    ], outer: true),
  ];
  for (var i = 0; i < nx; i++) {
    for (var j = 0; j < ny; j++) {
      final cx = (i + 0.5) * pitch;
      final cy = (j + 0.5) * pitch;
      final v0 = vertex(<double>[cx + r, cy, 0]);
      final v1 = vertex(<double>[cx + r, cy, thick]);
      final e0 = circle(v0, cx, cy, 0);
      final e1 = circle(v1, cx, cy, thick);
      final seam = line(
        v0,
        <double>[cx + r, cy, 0],
        v1,
        <double>[cx + r, cy, thick],
      );
      final wall = add("CYLINDRICAL_SURFACE('',#${frame(cx, cy, 0)},$r)");
      faces.add(
        face(
          <int>[
            bound(<int>[
              oriented(e0, false),
              oriented(seam, true),
              oriented(e1, true),
              oriented(seam, false),
            ], outer: true),
          ],
          wall,
          false, // the material is outside a hole's wall
        ),
      );
      topBounds.add(bound(<int>[oriented(e1, false)]));
      bottomBounds.add(bound(<int>[oriented(e0, true)]));
    }
  }
  faces
    ..add(face(topBounds, add("PLANE('',#${frame(0, 0, thick)})"), true))
    ..add(face(bottomBounds, add("PLANE('',#${frame(0, 0, 0)})"), false));
  for (var i = 0; i < 4; i++) {
    final a = corners[i];
    final b = corners[(i + 1) % 4];
    final length = i.isEven ? w : h;
    final along = direction((b[0] - a[0]) / length, (b[1] - a[1]) / length, 0);
    final outward = direction(
      (b[1] - a[1]) / length,
      -(b[0] - a[0]) / length,
      0,
    );
    final side = add(
      "PLANE('',#${frame(a[0], a[1], 0, axis: outward, ref: along)})",
    );
    faces.add(
      face(
        <int>[
          bound(<int>[
            oriented(bottom[i], true),
            oriented(posts[(i + 1) % 4], true),
            oriented(top[i], false),
            oriented(posts[i], false),
          ], outer: true),
        ],
        side,
        true,
      ),
    );
  }
  final shell = add("CLOSED_SHELL('',(${refs(faces)}))");
  add("MANIFOLD_SOLID_BREP('sheet',#$shell)");
  out.write('ENDSEC;\nEND-ISO-10303-21;\n');
  return out.toString();
}

// ── Parasolid transmit files ───────────────────────────────────────────────
//
// Parts made up for these tests and written out in the Parasolid transmit
// format: sizes in metres, every node laid out as the schema the file names
// lays it out.

/// A block 80 × 25 × 40 mm with a corner at the origin, as text in a schema
/// old enough to be laid out by the table alone. Three of its faces lie on
/// planes that look into the block and are turned over by their sense, and a
/// note is hung on it: a node of a kind a viewer has no use for, whose length
/// the file gives.
const String _xtBlockText = r'''
**ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz**************************
**PARASOLID !"#$%&'()*+,-./:;<=>?@[\]^_`{|}~0123456789**************************
**PART1;
MC=fixture;
MC_MODEL=none;
MC_ID=none;
OS=none;
OS_RELEASE=none;
FRU=written_for_a_test;
APPL=linesight_tests;
SITE=none;
USER=none;
FORMAT=text;
GUISE=transmit;
KEY=block;
FILE=block.x_t;
DATE=10-dec-2026;
**PART2;
SCH=SCH_1300000_13006;
USFLD_SIZE=0;
**PART3;
**END_OF_HEADER*****************************************************************
T51 : TRANSMIT FILE created by modeller version 130000017 SCH_1300000_130060 12
 1 62 0 0 0 0 0 0 1000 1e-08 0 0 0 1 0 1 1 4 0 0 0 2 0 0 19 2 1 0 1 3 0 5 V19 3
 2 0 1 0 2 4 S13 4 3 0 1 0 47 0 0 3 0 13 5 4 0 0 0 0 0 0 2 47 29 6 5 0 7 0 0 0 0
 0 18 7 6 0 52 0 0 6 ?1 29 8 7 0 9 0 0 .08 0 0 18 9 8 0 51 0 0 8 ?1 29 10 9 0 11
 0 0 0 .025 0 18 11 10 0 49 0 0 10 ?1 29 12 11 0 13 0 0 .08 .025 0 18 13 12 0 50
 0 0 12 ?1 29 14 13 0 15 0 0 0 0 .04 18 15 14 0 59 0 0 14 ?1 29 16 15 0 17 0 0 .
08 0 .04 18 17 16 0 56 0 0 16 ?1 29 18 17 0 19 0 0 0 .025 .04 18 19 18 0 58 0 0
 18 ?1 29 20 19 0 21 0 0 .08 .025 .04 18 21 20 0 57 0 0 20 ?1 30 22 21 0 23 0 0
 0 +0 0 0 1 0 0 16 23 22 0 ?63 0 0 22 0 0 1 30 24 23 0 25 0 0 0 +0 .025 0 1 0 0
 16 25 24 0 ?50 0 0 24 0 0 1 30 26 25 0 27 0 0 0 +0 0 .04 1 0 0 16 27 26 0 ?56 0
 0 26 0 0 1 30 28 27 0 29 0 0 0 +0 .025 .04 1 0 0 16 29 28 0 ?71 0 0 28 0 0 1 30
 30 29 0 31 0 0 0 +0 0 0 0 1 0 16 31 30 0 ?49 0 0 30 0 0 1 30 32 31 0 33 0 0 0 +
.08 0 0 0 1 0 16 33 32 0 ?84 0 0 32 0 0 1 30 34 33 0 35 0 0 0 +0 0 .04 0 1 0 16
 35 34 0 ?78 0 0 34 0 0 1 30 36 35 0 37 0 0 0 +.08 0 .04 0 1 0 16 37 36 0 ?57 0
 0 36 0 0 1 30 38 37 0 39 0 0 0 +0 0 0 0 0 1 16 39 38 0 ?77 0 0 38 0 0 1 30 40 3
9 0 41 0 0 0 +.08 0 0 0 0 1 16 41 40 0 ?64 0 0 40 0 0 1 30 42 41 0 43 0 0 0 +0 .
025 0 0 0 1 16 43 42 0 ?70 0 0 42 0 0 1 30 44 43 0 45 0 0 0 +.08 .025 0 0 0 1 16
 45 44 0 ?85 0 0 44 0 0 1 50 46 45 0 47 0 0 0 +0 0 0 0 0 1 1 0 0 14 47 46 0 ?54
 0 48 4 46 -0 0 54 0 5 15 48 47 0 49 47 0 17 49 0 48 50 52 11 80 31 0 0 +17 50 0
 48 51 49 13 73 25 0 0 +17 51 0 48 52 50 9 84 33 0 0 -17 52 0 48 49 51 7 63 23 0
 0 -50 53 48 0 54 0 0 0 +0 0 .04 0 0 1 1 0 0 14 54 49 0 ?61 47 55 4 53 +0 0 61 4
7 5 15 55 50 0 56 54 0 17 56 0 55 57 59 17 65 27 0 0 +17 57 0 55 58 56 21 86 37
 0 0 +17 58 0 55 59 57 19 71 29 0 0 -17 59 0 55 56 58 15 78 35 0 0 -50 60 51 0 6
1 0 0 0 +0 0 0 0 -1 0 1 0 0 14 61 52 0 ?68 54 62 4 60 +0 0 68 54 5 15 62 53 0 63
 61 0 17 63 0 62 64 66 9 52 23 0 0 +17 64 0 62 65 63 17 87 41 0 0 +17 65 0 62 66
 64 15 56 27 0 0 -17 66 0 62 63 65 7 77 39 0 0 -50 67 54 0 68 0 0 0 +0 .025 0 0
 -1 0 1 0 0 14 68 55 0 ?75 61 69 4 67 -0 0 75 61 5 15 69 56 0 70 68 0 17 70 0 69
 71 73 19 79 43 0 0 +17 71 0 69 72 70 21 58 29 0 0 +17 72 0 69 73 71 13 85 45 0
 0 -17 73 0 69 70 72 11 50 25 0 0 -50 74 57 0 75 0 0 0 +0 0 0 1 0 0 0 1 0 14 75
 58 0 ?82 68 76 4 74 -0 0 82 68 5 15 76 59 0 77 75 0 17 77 0 76 78 80 15 66 39 0
 0 +17 78 0 76 79 77 19 59 35 0 0 +17 79 0 76 80 78 11 70 43 0 0 -17 80 0 76 77
 79 7 49 31 0 0 -50 81 60 0 82 0 0 0 +.08 0 0 1 0 0 0 1 0 14 82 61 0 ?0 75 83 4
 81 +0 0 0 75 5 15 83 62 0 84 82 0 17 84 0 83 85 87 13 51 33 0 0 +17 85 0 83 86
 84 21 72 45 0 0 +17 86 0 83 87 85 17 57 37 0 0 -17 87 0 83 84 86 9 64 41 0 0 -8
1 3 88 900 0 1 0 0 0 0 0 0 0 1 0
''';

/// The same block as binary: big-endian, every node's number kept one up.
const String _xtBlockBinary =
    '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';

/// A tube 40 mm across with a 24 mm bore, 30 mm tall, and a window cut
/// through its wall from 10 to 20 mm up, 0.8 radians wide, astride the
/// direction its circles are measured from. Its four rims are circles with
/// no vertex on them. The file carries its own layouts: FACE has a field more
/// than the schema it starts from, CIRCLE one fewer.
const String _xtTubeText = r'''
**ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz**************************
**PARASOLID !"#$%&'()*+,-./:;<=>?@[\]^_`{|}~0123456789**************************
**PART1;
MC=fixture;
MC_MODEL=none;
MC_ID=none;
OS=none;
OS_RELEASE=none;
FRU=written_for_a_test;
APPL=linesight_tests;
SITE=none;
USER=none;
FORMAT=text;
GUISE=transmit;
KEY=tube;
FILE=tube.x_t;
DATE=10-dec-2026;
**PART2;
SCH=SCH_3300000_33000_13006;
USFLD_SIZE=0;
**PART3;
**END_OF_HEADER*****************************************************************
T51 : TRANSMIT FILE created by modeller version 330000023 SCH_3300000_33000_1300
6231 0 12 255 1 82 0 0 0 0 0 0 1000 1e-08 0 0 0 1 0 1 1 4 0 0 0 2 0 0 19 255 2 1
 0 1 3 0 5 V19 3 2 0 1 0 2 4 S13 255 4 3 0 1 0 55 0 0 3 0 13 5 4 0 0 0 0 0 0 2 5
5 29 255 6 5 0 7 0 0 .018421219880057703 -.007788366846173011 .01 18 255 7 6 0 7
3 0 0 6 ?1 29 8 7 0 9 0 0 .018421219880057703 .007788366846173011 .01 18 9 8 0 7
6 0 0 8 ?1 29 10 9 0 11 0 0 .018421219880057703 .007788366846173011 .02 18 11 10
 0 75 0 0 10 ?1 29 12 11 0 13 0 0 .018421219880057703 -.007788366846173011 .02 1
8 13 12 0 74 0 0 12 ?1 29 14 13 0 15 0 0 .011052731928034621 -.00467302010770380
7 .01 18 15 14 0 87 0 0 14 ?1 29 16 15 0 17 0 0 .011052731928034621 .00467302010
7703807 .01 18 17 16 0 84 0 0 16 ?1 29 18 17 0 19 0 0 .011052731928034621 .00467
3020107703807 .02 18 19 18 0 85 0 0 18 ?1 29 20 19 0 21 0 0 .011052731928034621
 -.004673020107703807 .02 18 21 20 0 86 0 0 20 ?1 31 10 CCCCCDCCCCCZ22 21 0 23 0
 0 +0 0 0 0 0 1 1 0 0 .02 16 255 23 22 0 ?69 0 0 22 0 0 1 31 24 23 0 25 0 0 +0 0
 .03 0 0 1 1 0 0 .02 16 25 24 0 ?57 0 0 24 0 0 1 31 26 25 0 27 0 0 +0 0 0 0 0 1
 1 0 0 .012 16 27 26 0 ?65 0 0 26 0 0 1 31 28 27 0 29 0 0 +0 0 .03 0 0 1 1 0 0 .
012 16 29 28 0 ?82 0 0 28 0 0 1 31 30 29 0 31 0 0 +0 0 .01 0 0 1 1 0 0 .02 16 31
 30 0 ?92 0 0 30 0 0 1 31 32 31 0 33 0 0 +0 0 .02 0 0 1 1 0 0 .02 16 33 32 0 ?75
 0 0 32 0 0 1 31 34 33 0 35 0 0 +0 0 .01 0 0 1 1 0 0 .012 16 35 34 0 ?84 0 0 34
 0 0 1 31 36 35 0 37 0 0 +0 0 .02 0 0 1 1 0 0 .012 16 37 36 0 ?98 0 0 36 0 0 1 3
0 255 38 37 0 39 0 0 0 +.018421219880057703 -.007788366846173011 .01 0 0 1 16 39
 38 0 ?74 0 0 38 0 0 1 30 40 39 0 41 0 0 0 +.018421219880057703 .007788366846173
011 .01 0 0 1 16 41 40 0 ?113 0 0 40 0 0 1 30 42 41 0 43 0 0 0 +.011052731928034
621 -.004673020107703807 .01 0 0 1 16 43 42 0 ?105 0 0 42 0 0 1 30 44 43 0 45 0
 0 0 +.011052731928034621 .004673020107703807 .01 0 0 1 16 45 44 0 ?85 0 0 44 0
 0 1 30 46 45 0 47 0 0 0 +.011052731928034621 -.004673020107703807 .01 .92106099
4002885 -.3894183423086504 0 16 47 46 0 ?91 0 0 46 0 0 1 30 48 47 0 49 0 0 0 +.0
11052731928034621 .004673020107703807 .01 .921060994002885 .3894183423086504 0 1
6 49 48 0 ?112 0 0 48 0 0 1 30 50 49 0 51 0 0 0 +.011052731928034621 .0046730201
07703807 .02 .921060994002885 .3894183423086504 0 16 51 50 0 ?99 0 0 50 0 0 1 30
 52 51 0 53 0 0 0 +.011052731928034621 -.004673020107703807 .02 .921060994002885
 -.3894183423086504 0 16 53 52 0 ?106 0 0 52 0 0 1 50 255 54 53 0 55 0 0 0 +0 0
 .03 0 0 1 1 0 0 14 15 CCCI12 fixture_mark0 0 1 dCCCCCCCCCCCZ55 54 0 ?7 61 0 56
 4 54 +0 0 61 0 5 15 255 56 55 0 57 55 58 17 255 57 0 56 57 57 0 71 25 0 0 +15 5
8 56 0 59 55 0 17 59 0 58 59 59 0 82 29 0 0 -50 60 57 0 61 0 0 0 +0 0 0 0 0 1 1
 0 0 14 61 58 0 ?7 67 55 62 4 60 -0 0 67 55 5 15 62 59 0 63 61 64 17 63 0 62 63
 63 0 69 23 0 0 -15 64 60 0 65 61 0 17 65 0 64 65 65 0 80 27 0 0 +51 255 66 61 0
 67 0 0 0 +0 0 0 0 0 1 .02 1 0 0 14 67 62 0 ?7 78 61 68 4 66 +0 0 78 61 5 15 68
 63 0 69 67 70 17 69 0 68 69 69 0 63 23 0 0 +15 70 64 0 71 67 72 17 71 0 70 71 7
1 0 57 25 0 0 -15 72 65 0 73 67 0 17 73 0 72 74 76 7 92 31 0 0 -17 74 0 72 75 73
 13 107 39 0 0 +17 75 0 72 76 74 11 100 33 0 0 +17 76 0 72 73 75 9 113 41 0 0 -5
1 77 66 0 78 0 0 0 +0 0 0 0 0 1 .012 1 0 0 14 78 67 0 ?7 89 67 79 4 77 -0 0 89 6
7 5 15 79 68 0 80 78 81 17 80 0 79 80 80 0 65 27 0 0 -15 81 69 0 82 78 83 17 82
 0 81 82 82 0 59 29 0 0 +15 83 70 0 84 78 0 17 84 0 83 85 87 17 94 35 0 0 +17 85
 0 83 86 84 19 115 45 0 0 +17 86 0 83 87 85 21 98 37 0 0 -17 87 0 83 84 86 15 10
5 43 0 0 -50 88 71 0 89 0 0 0 +0 0 .01 0 0 1 1 0 0 14 89 72 0 ?7 96 78 90 4 88 +
0 0 96 78 5 15 90 73 0 91 89 0 17 91 0 90 92 94 7 108 47 0 0 +17 92 0 90 93 91 9
 73 31 0 0 +17 93 0 90 94 92 17 112 49 0 0 -17 94 0 90 91 93 15 84 35 0 0 -50 95
 74 0 96 0 0 0 +0 0 .02 0 0 -1 1 0 0 14 96 75 0 ?7 103 89 97 4 95 +0 0 103 89 5
 15 97 76 0 98 96 0 17 98 0 97 99 101 19 86 37 0 0 +17 99 0 97 100 98 11 114 51
 0 0 +17 100 0 97 101 99 13 75 33 0 0 -17 101 0 97 98 100 21 106 53 0 0 -50 102
 77 0 103 0 0 0 +.011052731928034621 -.004673020107703807 .01 .3894183423086505
 .9210609940028851 0 0 0 1 14 103 78 0 ?7 110 96 104 4 102 +0 0 110 96 5 15 104
 79 0 105 103 0 17 105 0 104 106 108 21 87 43 0 0 +17 106 0 104 107 105 13 101 5
3 0 0 +17 107 0 104 108 106 7 74 39 0 0 -17 108 0 104 105 107 15 91 47 0 0 -50 1
09 80 0 110 0 0 0 +.011052731928034621 .004673020107703807 .01 .3894183423086505
 -.9210609940028851 0 0 0 1 14 110 81 0 ?7 0 103 111 4 109 +0 0 0 103 5 15 111 8
2 0 112 110 0 17 112 0 111 113 115 9 93 49 0 0 +17 113 0 111 114 112 11 76 41 0
 0 +17 114 0 111 115 113 19 99 51 0 0 -17 115 0 111 112 114 17 85 45 0 0 -1 0
''';

CadModel _xt(List<int> bytes, {String fileName = 'part.x_t'}) =>
    CadModel.parse(Uint8List.fromList(bytes), fileName: fileName);

/// The volume a model's triangles enclose, measured along each axis in turn.
/// The three agree only when the triangles close a solid and face out of it.
List<double> _volumes(CadModel model) {
  var x = 0.0;
  var y = 0.0;
  var z = 0.0;
  for (final t in model.triangles) {
    final n = (t.b - t.a).cross(t.c - t.a);
    x += (t.a.x + t.b.x + t.c.x) / 6 * n.x;
    y += (t.a.y + t.b.y + t.c.y) / 6 * n.y;
    z += (t.a.z + t.b.z + t.c.z) / 6 * n.z;
  }
  return <double>[x, y, z];
}

CadModel _step(String source, {String fileName = 'part.step'}) =>
    CadModel.parse(Uint8List.fromList(utf8.encode(source)), fileName: fileName);

/// Total area of a model's triangles.
double _area(CadModel model) {
  var sum = 0.0;
  for (final t in model.triangles) {
    sum += (t.b - t.a).cross(t.c - t.a).length / 2;
  }
  return sum;
}

/// The volume a model's triangles enclose. It comes out right, and positive,
/// only when the triangles close a solid and every one of them is wound to
/// face out of it: one face inside out, or one missing, and it is far off.
double _volume(CadModel model) {
  var sum = 0.0;
  for (final t in model.triangles) {
    sum += t.a.dot((t.b - t.a).cross(t.c - t.a)) / 6;
  }
  return sum;
}

// ── reading the viewer's picture ─────────────────────────────────────────────

/// What a viewer painted, as the brightness (0–255) of each pixel of its
/// canvas.
class _Picture {
  _Picture(
    this._data,
    this._stride,
    this._left,
    this._top,
    this.width,
    this.height,
  );

  final ByteData _data;
  final int _stride;
  final int _left;
  final int _top;
  final int width;
  final int height;

  int at(int x, int y) {
    final o = ((_top + y) * _stride + _left + x) * 4;
    return (_data.getUint8(o) * 299 +
            _data.getUint8(o + 1) * 587 +
            _data.getUint8(o + 2) * 114) ~/
        1000;
  }

  int count(bool Function(int brightness) test) {
    var n = 0;
    for (var y = 0; y < height; y++) {
      for (var x = 0; x < width; x++) {
        if (test(at(x, y))) n++;
      }
    }
    return n;
  }

  /// Whether the 3 × 3 pixels round (x, y) are all one colour: no line runs
  /// through them.
  bool flatAt(int x, int y) {
    var low = 255;
    var high = 0;
    for (var dy = -1; dy <= 1; dy++) {
      for (var dx = -1; dx <= 1; dx++) {
        final b = at(x + dx, y + dy);
        low = math.min(low, b);
        high = math.max(high, b);
      }
    }
    return high - low <= 2;
  }
}

const ValueKey<String> _canvasKey = ValueKey<String>('cad-3d-canvas');

/// Shows [model] in a viewer. Passing the [boundary] an earlier call returned
/// gives the same viewer a new model, the way a screen does.
Future<GlobalKey> _pumpViewer(
  WidgetTester tester,
  CadModel model, {
  GlobalKey? boundary,
  double width = 520,
  double height = 260,
}) async {
  boundary ??= GlobalKey();
  // The boundary is round the whole app, so that a picture can be taken of
  // the full-screen view too, which is not inside the page that opened it.
  await tester.pumpWidget(
    RepaintBoundary(
      key: boundary,
      child: MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: width,
              child: Cad3dViewer(model: model, height: height),
            ),
          ),
        ),
      ),
    ),
  );
  return boundary;
}

/// A picture of the viewer's canvas: of [canvas] when more than one viewer is
/// on the screen.
Future<_Picture> _photograph(
  WidgetTester tester,
  GlobalKey boundary, {
  Finder? canvas,
}) async {
  final whole = tester.getRect(find.byKey(boundary));
  final area = tester.getRect(canvas ?? find.byKey(_canvasKey));
  late ByteData data;
  late int stride;
  await tester.runAsync(() async {
    final render =
        boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final image = await render.toImage(pixelRatio: 1);
    stride = image.width;
    data = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
    image.dispose();
  });
  return _Picture(
    data,
    stride,
    (area.left - whole.left).round(),
    (area.top - whole.top).round(),
    area.width.floor(),
    area.height.floor(),
  );
}

/// Where the part begins and ends along the row (or, with [down], the
/// column) through the middle of a picture.
(int, int) _extent(
  _Picture picture, {
  required bool blueprint,
  bool down = false,
}) {
  final length = down ? picture.height : picture.width;
  final across = down ? picture.width ~/ 2 : picture.height ~/ 2;
  int at(int i) => down ? picture.at(across, i) : picture.at(i, across);
  var first = 0;
  while (first < length - 1 && _isPaper(at(first), blueprint: blueprint)) {
    first++;
  }
  var last = length - 1;
  while (last > first && _isPaper(at(last), blueprint: blueprint)) {
    last--;
  }
  return (first, last);
}

// How bright each thing the viewer paints is, on white and on the blueprint.
// On white: the paper is white, faces are light greys, edges dark ink. On the
// blueprint: the paper is deep blue, faces lighter blues, edges white.
bool _isPaper(int b, {required bool blueprint}) =>
    blueprint ? b < 112 : b > 251;
bool _isFace(int b, {required bool blueprint}) =>
    blueprint ? (b >= 112 && b <= 190) : (b >= 175 && b <= 249);
bool _isEdge(int b, {required bool blueprint}) => blueprint ? b > 195 : b < 150;

void main() {
  tearDown(() => SoftErpTheme.usePalette(SoftErpPalette.light));

  test('CadModel.parse handles Binary STL, ASCII STL, OBJ, 3MF, DXF, STEP', () {
    final binaryStl = CadModel.parse(
      _buildBinaryStlCube(size: 50),
      fileName: 'housing.stl',
    );
    expect(binaryStl.format, 'STL');
    expect(binaryStl.hasGeometry, isTrue);
    expect(binaryStl.triangleCount, 4);
    expect(binaryStl.bounds, isNotNull);
    expect(binaryStl.bounds!.sizeX, closeTo(50, 0.01));
    expect(binaryStl.bounds!.sizeZ, closeTo(50, 0.01));

    const asciiStlSrc = '''
solid tri
  facet normal 0 0 1
    outer loop
      vertex 0 0 0
      vertex 30 0 0
      vertex 0 20 10
    endloop
  endfacet
endsolid tri
''';
    final asciiStl = CadModel.parse(
      Uint8List.fromList(utf8.encode(asciiStlSrc)),
      fileName: 'plate.STL',
    );
    expect(asciiStl.triangleCount, 1);
    expect(asciiStl.bounds!.sizeX, closeTo(30, 0.01));
    expect(asciiStl.bounds!.sizeY, closeTo(20, 0.01));
    expect(asciiStl.bounds!.sizeZ, closeTo(10, 0.01));

    const objSrc = '''
v 0 0 0
v 12 0 0
v 12 8 0
v 0 8 4
f 1 2 3 4
''';
    final obj = CadModel.parse(
      Uint8List.fromList(utf8.encode(objSrc)),
      fileName: 'bracket.obj',
    );
    expect(obj.format, 'OBJ');
    expect(obj.triangleCount, 2);
    expect(obj.bounds!.sizeX, closeTo(12, 0.01));
    expect(obj.bounds!.sizeZ, closeTo(4, 0.01));

    const threeMfModel = '''<?xml version="1.0" encoding="UTF-8"?>
<model unit="millimeter">
  <resources>
    <object id="1" type="model">
      <mesh>
        <vertices>
          <vertex x="0" y="0" z="0" />
          <vertex x="25" y="0" z="0" />
          <vertex x="0" y="15" z="5" />
        </vertices>
        <triangles>
          <triangle v1="0" v2="1" v3="2" />
        </triangles>
      </mesh>
    </object>
  </resources>
</model>''';
    final archive = Archive()
      ..addFile(
        ArchiveFile(
          '3D/3dmodel.model',
          utf8.encode(threeMfModel).length,
          utf8.encode(threeMfModel),
        ),
      );
    final threeMfBytes = Uint8List.fromList(ZipEncoder().encode(archive)!);
    final threeMf = CadModel.parse(threeMfBytes, fileName: 'gear.3mf');
    expect(threeMf.format, '3MF');
    expect(threeMf.triangleCount, 1);
    expect(threeMf.bounds!.sizeX, closeTo(25, 0.01));

    const dxfSrc = '''
0
SECTION
2
ENTITIES
0
LINE
10
0
20
0
11
80
21
40
0
ENDSEC
0
EOF
''';
    final dxf = CadModel.parse(
      Uint8List.fromList(utf8.encode(dxfSrc)),
      fileName: 'profile.dxf',
    );
    expect(dxf.format, 'DXF');
    expect(dxf.hasGeometry, isTrue);
    expect(dxf.bounds!.sizeX, closeTo(80, 0.01));
    expect(dxf.bounds!.sizeY, closeTo(40, 0.01));

    const stepSrc = '''
ISO-10303-21;
DATA;
#10=CARTESIAN_POINT('',(0.,0.,0.));
#11=CARTESIAN_POINT('',(100.,55.,22.));
ENDSEC;
''';
    final step = CadModel.parse(
      Uint8List.fromList(utf8.encode(stepSrc)),
      fileName: 'flange.step',
    );
    expect(step.format, 'STEP');
    expect(step.hasGeometry, isTrue);
    expect(step.pointCount, 2);
    expect(step.bounds!.sizeX, closeTo(100, 0.01));
    expect(step.bounds!.sizeZ, closeTo(22, 0.01));
  });

  group('STEP boundary representation', () {
    test('AP214 plate with a hole: faces, edges, units and exact envelope', () {
      final model = _step(_plateWithHoleAp214, fileName: 'plate.step');
      expect(model.format, 'STEP');
      expect(model.unitLabel, 'mm');
      expect(model.hasGeometry, isTrue);
      // Six flat faces and the wall of the hole; twelve straight edges, the
      // two rims of the hole and the seam of its wall; eight corners and one
      // vertex on each rim.
      expect(model.faceCount, 7);
      expect(model.edgeCount, 15);
      expect(model.pointCount, 10);
      expect(model.summaryNote, '7 faces · 15 edges');

      final bounds = model.bounds!;
      expect(bounds.minX, closeTo(0, 1e-9));
      expect(bounds.maxX, closeTo(60, 1e-9));
      expect(bounds.sizeY, closeTo(40, 1e-9));
      expect(bounds.sizeZ, closeTo(10, 1e-9));

      // Edges: each straight edge one segment, each rim 48 chords of its
      // circle, and the seam (where the wall's surface meets itself, which is
      // no edge of the part) not drawn at all.
      expect(model.segments, hasLength(12 + 2 * 48));
      var onRims = 0;
      for (final s in model.segments) {
        double fromAxis(CadPoint3 p) =>
            math.sqrt((p.x - 30) * (p.x - 30) + (p.y - 20) * (p.y - 20));
        final rim = fromAxis(s.a) < 7;
        if (!rim) continue;
        onRims++;
        expect(fromAxis(s.a), closeTo(6, 1e-9));
        expect(fromAxis(s.b), closeTo(6, 1e-9));
        expect(s.a.z, s.b.z, reason: 'a rim stays in its plane; no seam');
        expect(s.a.z == 0 || s.a.z == 10, isTrue);
        expect(
          (s.b - s.a).length,
          closeTo(2 * 6 * math.sin(math.pi / 48), 1e-9),
        );
      }
      expect(onRims, 2 * 48);

      // Faces: every one filled, wound to face outward, and the right size.
      expect(model.triangles, hasLength(model.triangleCount));
      const area =
          2 * (60 * 40 + 60 * 10 + 40 * 10) -
          2 * math.pi * 6 * 6 +
          2 * math.pi * 6 * 10;
      const volume = 60 * 40 * 10 - math.pi * 6 * 6 * 10;
      expect(_area(model), closeTo(area, area * 0.002));
      expect(_volume(model), closeTo(volume, volume * 0.002));

      var top = 0;
      var bottom = 0;
      var wall = 0;
      for (final t in model.triangles) {
        final zs = <double>[t.a.z, t.b.z, t.c.z];
        final na = t.na;
        if (na != null) {
          // The wall of the hole: shaded smoothly, by normals that lie flat
          // and point at the hole's axis, away from the metal.
          wall++;
          for (final (p, n) in <(CadPoint3, CadPoint3)>[
            (t.a, na),
            (t.b, t.nb!),
            (t.c, t.nc!),
          ]) {
            expect(n.length, closeTo(1, 1e-9));
            expect(n.z, closeTo(0, 1e-9));
            expect(n.x * (p.x - 30) + n.y * (p.y - 20), closeTo(-6, 1e-6));
          }
        } else if (zs.every((z) => z == 10)) {
          top++;
          expect(t.normal.z, closeTo(1, 1e-9));
        } else if (zs.every((z) => z == 0)) {
          bottom++;
          expect(t.normal.z, closeTo(-1, 1e-9));
        }
      }
      // A flat face with a hole: the outline's 4 corners and the rim's 48,
      // joined by a cut, make 52 triangles.
      expect(top, 52);
      expect(bottom, 52);
      expect(wall, greaterThanOrEqualTo(2 * 48 - 2));
    });

    test('AP203 bar drawn in inches comes out in millimetres, exactly', () {
      final model = _step(_roundBarAp203Inch, fileName: 'ROUND_BAR.stp');
      expect(model.format, 'STEP');
      expect(model.unitLabel, 'in→mm');
      expect(model.faceCount, 3);
      expect(model.edgeCount, 3);
      expect(model.summaryNote, '3 faces · 3 edges');

      // Ø1 in × 2 in. The widest points of the bar fall between the corners
      // of its 48-sided outline, yet the envelope is the true one.
      final bounds = model.bounds!;
      expect(bounds.sizeX, closeTo(25.4, 1e-6));
      expect(bounds.sizeY, closeTo(25.4, 1e-6));
      expect(bounds.sizeZ, closeTo(50.8, 1e-6));
      expect(bounds.minX, closeTo(-12.7, 1e-6));
      expect(bounds.toJson(), <String, dynamic>{
        'xMm': 25.4,
        'yMm': 25.4,
        'zMm': 50.8,
      });

      expect(model.segments, hasLength(2 * 48));
      for (final t in model.triangles) {
        for (final p in <CadPoint3>[t.a, t.b, t.c]) {
          expect(
            math.sqrt(p.x * p.x + p.y * p.y),
            lessThanOrEqualTo(12.7 + 1e-6),
          );
        }
      }
      const area = 2 * math.pi * 12.7 * 50.8 + 2 * math.pi * 12.7 * 12.7;
      const volume = math.pi * 12.7 * 12.7 * 50.8;
      expect(_area(model), closeTo(area, area * 0.01));
      expect(_volume(model), closeTo(volume, volume * 0.015));
    });

    test(
      'AP214 assembly: each placement of a part is drawn where it is put',
      () {
        final model = _step(_twoPinsAp214, fileName: 'fixture.step');
        expect(model.unitLabel, 'mm');
        // One pin (3 faces, 3 edges) placed twice.
        expect(model.faceCount, 6);
        expect(model.edgeCount, 6);

        // The first stands at the origin, along Z; the second lies along X
        // from x = 40, lifted to z = 5.
        final bounds = model.bounds!;
        expect(bounds.minX, closeTo(-5, 1e-6));
        expect(bounds.maxX, closeTo(70, 1e-6));
        expect(bounds.minY, closeTo(-5, 1e-6));
        expect(bounds.maxY, closeTo(5, 1e-6));
        expect(bounds.minZ, closeTo(0, 1e-6));
        expect(bounds.maxZ, closeTo(30, 1e-6));

        var standing = 0;
        var lying = 0;
        for (final t in model.triangles) {
          if (t.a.x <= 5 + 1e-6 && t.b.x <= 5 + 1e-6 && t.c.x <= 5 + 1e-6) {
            standing++;
          } else {
            lying++;
            for (final p in <CadPoint3>[t.a, t.b, t.c]) {
              expect(p.x, inInclusiveRange(40 - 1e-6, 70 + 1e-6));
              expect(
                math.sqrt(p.y * p.y + (p.z - 5) * (p.z - 5)),
                lessThanOrEqualTo(5 + 1e-6),
              );
            }
          }
        }
        expect(standing, greaterThan(0));
        expect(lying, standing);
        // Both still face outward after being turned.
        const volume = 2 * math.pi * 5 * 5 * 30;
        expect(_volume(model), closeTo(volume, volume * 0.015));
      },
    );

    test('statements over several lines, comments, awkward strings', () {
      final model = _step(_gussetAwkwardSyntax, fileName: 'gusset;v2.stp');
      expect(model.format, 'STEP');
      expect(model.faceCount, 1);
      expect(model.edgeCount, 3);
      // Three vertices; the one inside a comment is not there.
      expect(model.pointCount, 3);
      expect(model.summaryNote, '1 face · 3 edges');

      // The point (900, 900, 900) is inside a comment too.
      final bounds = model.bounds!;
      expect(bounds.maxX, closeTo(30, 1e-9));
      expect(bounds.maxY, closeTo(40, 1e-9));
      expect(bounds.sizeZ, 0);

      expect(model.segments, hasLength(3));
      expect(model.triangles, hasLength(1));
      expect(_area(model), closeTo(600, 1e-9));
      expect(model.triangles.single.normal.z, closeTo(1, 1e-12));
    });

    test('a B-spline edge is followed along its curve', () {
      final model = _step(_camWithSplineEdge, fileName: 'cam.stp');
      expect(model.faceCount, 1);
      expect(model.edgeCount, 2);

      // The straight edge is one segment; the spline turns half a circle and
      // is cut as finely as an arc turning that far would be.
      expect(model.segments.length, greaterThanOrEqualTo(1 + 20));
      for (final s in model.segments) {
        for (final p in <CadPoint3>[s.a, s.b]) {
          // x(t) rises with t: find t, and y must be the curve's y there.
          var low = 0.0;
          var high = 1.0;
          for (var i = 0; i < 60; i++) {
            final t = (low + high) / 2;
            if (30 * t * t * (3 - 2 * t) < p.x) {
              low = t;
            } else {
              high = t;
            }
          }
          final t = (low + high) / 2;
          if (p.y.abs() < 1e-9) continue; // on the straight edge
          expect(p.y, closeTo(60 * t * (1 - t), 1e-6));
          expect(p.z, closeTo(0, 1e-9));
        }
      }
      final bounds = model.bounds!;
      expect(bounds.sizeX, closeTo(30, 1e-9));
      expect(bounds.sizeY, closeTo(15, 0.05));
      // The area under the curve is exactly 360.
      expect(_area(model), closeTo(360, 360 * 0.01));
      // The face is stated against its plane's normal, which points down.
      for (final t in model.triangles) {
        expect(t.normal.z, closeTo(-1, 1e-9));
      }
    });

    test('a damaged spline is drawn straight, not followed off a cliff', () {
      // A knot said to be repeated two thousand million times: taken at its
      // word, that is a list of sixteen gigabytes.
      final damaged = _camWithSplineEdge.replaceFirst(
        '(4,4),(0.,1.)',
        '(4,2000000000),(0.,1.)',
      );
      expect(damaged, isNot(_camWithSplineEdge));
      final watch = Stopwatch()..start();
      final model = _step(damaged, fileName: 'cam.stp');
      watch.stop();
      expect(watch.elapsed, lessThan(const Duration(seconds: 5)));
      expect(model.format, 'STEP');
      expect(model.edgeCount, 2);
      // The edge is still there, from vertex to vertex, by way of the points
      // that steer the curve: three straight pieces, and the straight edge.
      expect(model.segments, hasLength(3 + 1));
      expect(model.bounds!.sizeX, closeTo(30, 1e-9));
      expect(model.bounds!.sizeY, closeTo(20, 1e-9));
    });

    test('a turned face: SURFACE_OF_REVOLUTION and CONICAL_SURFACE alike', () {
      // The slanted face of a frustum, as a line swept round the axis and as
      // the cone it is.
      const area = math.pi * 16 * 8.94427191 + math.pi * (100 + 36);
      const volume = math.pi * 8 * (100 + 60 + 36) / 3;
      for (final lateral in <String>[
        "#20=SURFACE_OF_REVOLUTION('',#17,#19);",
        "#40=DIRECTION('',(0.,0.,-1.));\n"
            "#41=AXIS2_PLACEMENT_3D('',#5,#40,#3);\n"
            "#20=CONICAL_SURFACE('',#41,6.,0.463647609);",
      ]) {
        final model = _step(_frustum(lateral), fileName: 'frustum.step');
        expect(model.faceCount, 3, reason: lateral);
        expect(model.edgeCount, 3, reason: lateral);
        expect(
          model.triangles,
          hasLength(model.triangleCount),
          reason: lateral,
        );
        final bounds = model.bounds!;
        expect(bounds.sizeX, closeTo(20, 1e-6), reason: lateral);
        expect(bounds.sizeY, closeTo(20, 1e-6), reason: lateral);
        expect(bounds.sizeZ, closeTo(8, 1e-6), reason: lateral);
        expect(_area(model), closeTo(area, area * 0.01), reason: lateral);
        expect(
          _volume(model),
          closeTo(volume, volume * 0.015),
          reason: lateral,
        );
        // The slanted face is shaded smoothly: its normals lean outward and up.
        final smooth = model.triangles.where((t) => t.na != null).toList();
        expect(smooth, isNotEmpty, reason: lateral);
        for (final t in smooth) {
          final n = t.na!;
          expect(n.z, closeTo(0.4472135955, 1e-3), reason: lateral);
          expect(n.x * t.a.x + n.y * t.a.y, greaterThan(0), reason: lateral);
        }
      }
    });

    test('points with nothing joining them are still a cloud', () {
      final model = _step(_pointsOnly, fileName: 'scan.stp');
      expect(model.format, 'STEP');
      expect(model.hasGeometry, isTrue);
      expect(model.faceCount, 0);
      expect(model.edgeCount, 0);
      expect(model.triangles, isEmpty);
      // Two points in space; the third has two coordinates and is not.
      expect(model.pointCount, 2);
      expect(model.points, hasLength(2));
      final bounds = model.bounds!;
      expect(bounds.sizeX, closeTo(25, 1e-9));
      expect(bounds.sizeY, closeTo(40, 1e-9));
      expect(bounds.sizeZ, closeTo(6, 1e-9));
    });

    test('a sheet with 120 holes has every hole cut out of it', () {
      final model = _step(_perforatedSheet(12, 10), fileName: 'sheet.step');
      expect(model.faceCount, 120 + 6);
      expect(model.edgeCount, 12 + 3 * 120);
      expect(model.triangles, hasLength(model.triangleCount));
      expect(model.summaryNote, '126 faces · 372 edges');
      final bounds = model.bounds!;
      expect(bounds.sizeX, closeTo(120, 1e-9));
      expect(bounds.sizeY, closeTo(100, 1e-9));
      expect(bounds.sizeZ, closeTo(4, 1e-9));
      const holes = 120 * math.pi * 3 * 3;
      const area =
          2 * (120 * 100 - holes) +
          2 * (120 + 100) * 4 +
          120 * 2 * math.pi * 3 * 4;
      const volume = (120 * 100 - holes) * 4;
      expect(_area(model), closeTo(area, area * 0.01));
      expect(_volume(model), closeTo(volume, volume * 0.02));
    });

    test('a sheet with 1,080 holes stays inside what a screen redraws', () {
      final source = _perforatedSheet(36, 30);
      final watch = Stopwatch()..start();
      final model = _step(source, fileName: 'tube-plate.step');
      watch.stop();
      // A generous bound: it takes a fraction of a second, and took many
      // seconds before the cutter sorted corners into a grid.
      expect(watch.elapsed, lessThan(const Duration(seconds: 10)));

      expect(model.faceCount, 1080 + 6);
      expect(model.edgeCount, 12 + 3 * 1080);
      expect(model.triangleCount, greaterThan(14000));
      expect(model.triangles.length, lessThanOrEqualTo(14000));
      expect(model.segments.length, lessThanOrEqualTo(24000));
      final bounds = model.bounds!;
      expect(bounds.sizeX, closeTo(360, 1e-9));
      expect(bounds.sizeY, closeTo(300, 1e-9));
      expect(bounds.sizeZ, closeTo(4, 1e-9));

      // What could not be drawn in full is said, not hidden: the sheet is
      // filled and each hole shown by its outline.
      expect(model.summaryNote, startsWith('1086 faces · 3252 edges'));
      expect(model.summaryNote, contains('shown by their outlines'));
      // Every hole still has both its rims, in fewer chords each.
      final rims = model.segments
          .where((s) => s.a.z == s.b.z && (s.b - s.a).length < 6)
          .length;
      expect(rims % (2 * 1080), 0);
      expect(rims ~/ (2 * 1080), greaterThanOrEqualTo(3));
      // And the sheet is filled, top and bottom.
      final top = model.triangles
          .where((t) => t.a.z == 4 && t.b.z == 4 && t.c.z == 4)
          .fold<double>(
            0,
            (sum, t) => sum + (t.b - t.a).cross(t.c - t.a).length / 2,
          );
      expect(top, closeTo(360 * 300, 1));
    });
  });

  group('Parasolid transmit files', () {
    // What is left of the tube once the window is out of its wall.
    final tubeVolume = (20 * 20 - 12 * 12) * (math.pi * 30 - 0.8 * 10 / 2);
    final tubeArea =
        2 * math.pi * (20 + 12) * 30 + // the two walls
        2 * math.pi * (20 * 20 - 12 * 12) - // the two ends
        (20 + 12) * 0.8 * 10 + // less the window, out of each wall
        (20 * 20 - 12 * 12) * 0.8 + // its floor and ceiling
        2 * (20 - 12) * 10; // and its two sides

    void expectBlock(CadModel model) {
      expect(model.format, 'PARASOLID');
      final b = model.bounds!;
      expect(b.minX, closeTo(0, 1e-9));
      expect(b.minY, closeTo(0, 1e-9));
      expect(b.minZ, closeTo(0, 1e-9));
      expect(b.sizeX, closeTo(80, 1e-9));
      expect(b.sizeY, closeTo(25, 1e-9));
      expect(b.sizeZ, closeTo(40, 1e-9));
      expect(model.triangles, hasLength(12));
      expect(model.segments, hasLength(12));
      expect(_area(model), closeTo(2 * (80 * 25 + 80 * 40 + 25 * 40), 1e-6));
      // Each face looks out of the block, the turned-over ones too.
      for (final v in _volumes(model)) {
        expect(v, closeTo(80 * 25 * 40, 1e-6));
      }
      expect(model.summaryNote, contains('6 faces · 12 edges'));
    }

    test('are known by each of their four extensions', () {
      for (final name in <String>['a.x_t', 'B.X_B', 'c.xmt_txt', 'd.xmt_bin']) {
        expect(CadModel.detectFormat(name), 'PARASOLID', reason: name);
      }
    });

    test('a block in text reads in millimetres, to the last digit', () {
      // Windows line ends, as most systems that write these files leave them.
      expectBlock(_xt(utf8.encode(_xtBlockText.replaceAll('\n', '\r\n'))));
      expectBlock(_xt(utf8.encode(_xtBlockText)));
    });

    test('the same block in binary reads the same', () {
      expectBlock(_xt(base64Decode(_xtBlockBinary), fileName: 'part.x_b'));
    });

    test('a file that carries its own layouts is read by them', () {
      final model = _xt(utf8.encode(_xtTubeText));
      expect(model.format, 'PARASOLID');
      final b = model.bounds!;
      expect(b.minX, closeTo(-20, 1e-9));
      expect(b.minY, closeTo(-20, 1e-9));
      expect(b.minZ, closeTo(0, 1e-9));
      expect(b.sizeX, closeTo(40, 1e-9));
      expect(b.sizeY, closeTo(40, 1e-9));
      expect(b.sizeZ, closeTo(30, 1e-9));
      expect(model.summaryNote, contains('8 faces · 16 edges'));
      expect(model.summaryNote, isNot(contains('shown by their')));
      // Flat facets lie inside the round walls they stand for, so the
      // figures fall a little short, never over.
      expect(_area(model), closeTo(tubeArea, tubeArea * 0.01));
      expect(_area(model), lessThan(tubeArea));
    });

    test('a window astride the seam of a tube is cut out of the wall', () {
      // A tube has no seam of its own in these files: the reader cuts the
      // wall open somewhere to lay it flat, and a hole lying across that cut
      // used to be smeared round the whole wall.
      final model = _xt(utf8.encode(_xtTubeText));
      for (final v in _volumes(model)) {
        expect(v, closeTo(tubeVolume, tubeVolume * 0.015));
        expect(v, lessThan(tubeVolume));
      }
      // Nothing of either wall is left standing in the window.
      for (final radius in <double>[20, 12]) {
        var wall = 0.0;
        for (final t in model.triangles) {
          bool on(CadPoint3 p) =>
              (math.sqrt(p.x * p.x + p.y * p.y) - radius).abs() < 1e-6;
          if (!on(t.a) || !on(t.b) || !on(t.c)) continue;
          // Of the wall, not a sliver of an end that lies along its rim.
          if ((t.a.z - t.b.z).abs() < 1e-9 && (t.a.z - t.c.z).abs() < 1e-9) {
            continue;
          }
          wall += (t.b - t.a).cross(t.c - t.a).length / 2;
          final x = (t.a.x + t.b.x + t.c.x) / 3;
          final y = (t.a.y + t.b.y + t.c.y) / 3;
          final z = (t.a.z + t.b.z + t.c.z) / 3;
          expect(
            math.atan2(y, x).abs() < 0.33 && z > 11 && z < 19,
            isFalse,
            reason: 'a facet of the r=$radius wall in the window',
          );
        }
        final whole = radius * (2 * math.pi * 30 - 0.8 * 10);
        expect(wall, closeTo(whole, whole * 0.012));
      }
    });

    test('what is not a part is turned away in words', () {
      const head = ': TRANSMIT FILE created by modeller version 1300000';
      expect(_xtBlockText, contains('T${head.length} $head'));

      final stl = _xt(utf8.encode('solid cube\n  facet normal 0 0 1\n' * 3));
      expect(stl.summaryNote, contains('not a Parasolid file'));
      expect(stl.triangles, isEmpty);

      // A whole session saved as one file, which is not a part.
      const session =
          ': TRANSMIT FILE (partition) created by modeller version 1300000';
      final partition = _xt(
        utf8.encode(
          _xtBlockText.replaceFirst(
            'T${head.length} $head',
            'T${session.length} $session',
          ),
        ),
      );
      expect(partition.summaryNote, contains('partition file'));

      final old = _xt(
        utf8.encode(
          _xtBlockText.replaceAll('SCH_1300000_13006', 'SCH_0700000_07007'),
        ),
      );
      expect(old.summaryNote, contains('before version 8'));

      // Laid out as a modeller newer than any this reader knows lays it
      // out, and without saying how: the block's nodes do not fit.
      final newer = _xt(
        utf8.encode(
          _xtBlockText.replaceAll('SCH_1300000_13006', 'SCH_9900000_99000'),
        ),
      );
      expect(newer.triangles, isEmpty);
      expect(newer.summaryNote, isNotEmpty);
    });

    test('a file cut short or scrambled is turned away without a throw', () {
      final good = Uint8List.fromList(utf8.encode(_xtTubeText));
      final data = _xtTubeText.indexOf('**END_OF_HEADER');
      expect(data, greaterThan(0));
      // Nothing at all is a file not loaded yet, and says nothing.
      expect(_xt(const <int>[]).summaryNote, isEmpty);
      for (final cut in <int>[
        9,
        data + 20,
        data + 400,
        3000,
        good.length - 60,
      ]) {
        final model = _xt(good.sublist(0, cut));
        expect(model.format, 'PARASOLID');
        expect(model.triangles, isEmpty, reason: 'cut at $cut');
        expect(model.summaryNote, isNotEmpty, reason: 'cut at $cut');
      }
      final random = math.Random(5);
      for (var round = 0; round < 60; round++) {
        final bad = Uint8List.fromList(good);
        for (var k = 0; k < 20; k++) {
          final at = data + 90 + random.nextInt(bad.length - data - 90);
          if (bad[at] >= 0x30 && bad[at] <= 0x39) {
            bad[at] = 0x30 + random.nextInt(10);
          }
        }
        final model = _xt(bad);
        for (final t in model.triangles) {
          for (final p in <CadPoint3>[t.a, t.b, t.c]) {
            expect(p.x.isFinite && p.y.isFinite && p.z.isFinite, isTrue);
          }
        }
        for (final s in model.segments) {
          for (final p in <CadPoint3>[s.a, s.b]) {
            expect(p.x.isFinite && p.y.isFinite && p.z.isFinite, isTrue);
          }
        }
      }
    });
  });

  testWidgets('Cad3dViewer renders controls, orbit drag, and Blueprint mode', (
    tester,
  ) async {
    final model = CadModel.parse(
      _buildBinaryStlCube(size: 40),
      fileName: 'cube.stl',
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 520,
            child: Cad3dViewer(model: model, height: 220),
          ),
        ),
      ),
    );
    expect(find.byKey(const ValueKey<String>('cad-3d-canvas')), findsOneWidget);
    expect(find.textContaining('STL'), findsWidgets);
    expect(find.textContaining('Iso'), findsOneWidget);
    expect(find.textContaining('Wire'), findsOneWidget);

    await tester.drag(
      find.byKey(const ValueKey<String>('cad-3d-canvas')),
      const Offset(45, -20),
    );
    await tester.tap(find.text('Wire'));
    await tester.tap(find.text('Top'));
    await tester.pump();

    SoftErpTheme.usePalette(SoftErpPalette.dark);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 520,
            child: Cad3dViewer(model: model, height: 220),
          ),
        ),
      ),
    );
    expect(find.byKey(const ValueKey<String>('cad-3d-canvas')), findsOneWidget);
  });

  group('Cad3dViewer with a STEP solid', () {
    for (final blueprint in <bool>[false, true]) {
      testWidgets('faces filled, edges crisp, hidden edges hidden '
          '(${blueprint ? 'Blueprint' : 'light'})', (tester) async {
        if (blueprint) SoftErpTheme.usePalette(SoftErpPalette.dark);
        final model = _step(_plateWithHoleAp214, fileName: 'plate.step');
        final boundary = await _pumpViewer(tester, model);
        expect(find.textContaining('7 faces · 15 edges'), findsOneWidget);

        // ── from above: the plate, its outline, and the hole through it ──
        await tester.tap(find.text('Top'));
        await tester.pump();
        var picture = await _photograph(tester, boundary);
        final cx = picture.width ~/ 2;
        final cy = picture.height ~/ 2;
        expect(
          _isPaper(picture.at(4, 4), blueprint: blueprint),
          isTrue,
          reason: 'nothing is drawn in the corner of the canvas',
        );
        expect(
          _isPaper(picture.at(cx, cy), blueprint: blueprint),
          isTrue,
          reason: 'the hole is open: the paper shows through it',
        );
        // Out from the middle along the row: where the plate ends.
        var right = picture.width - 1;
        while (right > cx &&
            _isPaper(picture.at(right, cy), blueprint: blueprint)) {
          right--;
        }
        expect(right - cx, greaterThan(40), reason: 'the plate has a size');
        // The hole is a fifth of the way out; this is well onto the face.
        final onFace = cx + ((right - cx) * 0.6).round();
        expect(
          _isFace(picture.at(onFace, cy), blueprint: blueprint),
          isTrue,
          reason: 'the top face is filled (${picture.at(onFace, cy)})',
        );
        expect(picture.flatAt(onFace, cy), isTrue);
        var rim = false;
        for (var x = cx; x < onFace; x++) {
          rim = rim || _isEdge(picture.at(x, cy), blueprint: blueprint);
        }
        expect(rim, isTrue, reason: 'the rim of the hole is drawn as a line');
        var outline = false;
        for (var x = onFace; x <= math.min(right + 2, picture.width - 1); x++) {
          outline = outline || _isEdge(picture.at(x, cy), blueprint: blueprint);
        }
        expect(outline, isTrue, reason: 'the edge of the plate is a line');

        // ── at an angle: shaded faces, and only the edges in view ────────
        await tester.tap(find.text('Iso'));
        await tester.pump();
        picture = await _photograph(tester, boundary);
        expect(
          picture.count((b) => _isFace(b, blueprint: blueprint)),
          greaterThan(5000),
          reason: 'the faces are filled',
        );
        expect(
          picture.count((b) => _isEdge(b, blueprint: blueprint)),
          greaterThan(300),
          reason: 'the edges are drawn over them',
        );

        await tester.tap(find.text('Wire'));
        await tester.pump();
        final wire = await _photograph(tester, boundary);
        final paper = wire.at(4, 4);
        // Where the wire view has a line and the shaded view has unbroken
        // face: an edge on the far side, which the part itself hides.
        var hidden = 0;
        for (var y = 1; y < picture.height - 1; y++) {
          for (var x = 1; x < picture.width - 1; x++) {
            if ((wire.at(x, y) - paper).abs() > 40 &&
                _isFace(picture.at(x, y), blueprint: blueprint) &&
                picture.flatAt(x, y)) {
              hidden++;
            }
          }
        }
        expect(
          hidden,
          greaterThan(60),
          reason: 'edges behind the part show in Wire and not when shaded',
        );
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('footer names the unit, and follows a change of model', (
      tester,
    ) async {
      final bar = _step(_roundBarAp203Inch, fileName: 'ROUND_BAR.stp');
      final boundary = await _pumpViewer(tester, bar);
      expect(find.text('STEP'), findsOneWidget);
      expect(find.text('ROUND_BAR.stp'), findsOneWidget);
      expect(find.textContaining('25.4 × 25.4 × 50.8 mm'), findsOneWidget);
      expect(find.textContaining('in→mm'), findsOneWidget);
      expect(find.textContaining('3 faces · 3 edges'), findsOneWidget);

      // The same viewer, handed another part: the picture is of the new one.
      final gusset = _step(_gussetAwkwardSyntax, fileName: 'gusset.stp');
      await _pumpViewer(tester, gusset, boundary: boundary);
      expect(find.text('gusset.stp'), findsOneWidget);
      expect(find.textContaining('1 face · 3 edges'), findsOneWidget);
      expect(find.textContaining('in→mm'), findsNothing);
      await tester.tap(find.text('Top'));
      await tester.pump();
      final picture = await _photograph(tester, boundary);
      // A right-angled triangle seen from above fills half the box round it;
      // the bar, a disc from above, would fill four fifths.
      var left = picture.width;
      var right = 0;
      var top = picture.height;
      var bottom = 0;
      var filled = 0;
      for (var y = 0; y < picture.height; y++) {
        for (var x = 0; x < picture.width; x++) {
          if (_isPaper(picture.at(x, y), blueprint: false)) continue;
          filled++;
          left = math.min(left, x);
          right = math.max(right, x);
          top = math.min(top, y);
          bottom = math.max(bottom, y);
        }
      }
      final box = (right - left + 1) * (bottom - top + 1);
      expect(box, greaterThan(4000));
      expect(filled / box, inInclusiveRange(0.45, 0.6));
      await tester.drag(find.byKey(_canvasKey), const Offset(30, 12));
      await tester.pump();
      expect(tester.takeException(), isNull);
    });

    testWidgets('a STEP file at the display limits turns without a hitch', (
      tester,
    ) async {
      final model = _step(
        _perforatedSheet(36, 30),
        fileName: 'tube-plate.step',
      );
      final boundary = await _pumpViewer(tester, model);
      for (var i = 0; i < 6; i++) {
        await tester.drag(find.byKey(_canvasKey), const Offset(24, 3));
        await tester.pump();
      }
      var picture = await _photograph(tester, boundary);
      expect(
        picture.count((b) => _isFace(b, blueprint: false)),
        greaterThan(5000),
        reason: 'the sheet is filled',
      );
      expect(tester.takeException(), isNull);

      // The same, as lines only, on the blueprint.
      await tester.tap(find.text('Wire'));
      await tester.pump();
      SoftErpTheme.usePalette(SoftErpPalette.dark);
      await _pumpViewer(tester, model, boundary: boundary);
      await tester.drag(find.byKey(_canvasKey), const Offset(-40, 30));
      await tester.pump();
      picture = await _photograph(tester, boundary);
      expect(
        picture.count((b) => !_isPaper(b, blueprint: true)),
        greaterThan(1000),
        reason: 'the edges are drawn',
      );
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('Cad3dViewer shows a Parasolid part with its envelope', (
    tester,
  ) async {
    final model = _xt(utf8.encode(_xtTubeText), fileName: 'tube.x_t');
    final boundary = await _pumpViewer(tester, model);
    expect(find.text('PARASOLID'), findsOneWidget);
    expect(find.textContaining('40.0 × 40.0 × 30.0 mm'), findsOneWidget);
    expect(find.textContaining('8 faces · 16 edges'), findsOneWidget);

    // From above: the bore is open, and the wall round it is filled.
    await tester.tap(find.text('Top'));
    await tester.pump();
    final picture = await _photograph(tester, boundary);
    final cx = picture.width ~/ 2;
    final cy = picture.height ~/ 2;
    expect(_isPaper(picture.at(cx, cy), blueprint: false), isTrue);
    var filled = 0;
    for (var x = cx; x < picture.width; x++) {
      if (_isFace(picture.at(x, cy), blueprint: false)) filled++;
    }
    expect(filled, greaterThan(8));
    expect(tester.takeException(), isNull);
  });

  group('Cad3dViewer for a close look', () {
    testWidgets('nothing to read is small, and the part is named large', (
      tester,
    ) async {
      final model = _step(_roundBarAp203Inch, fileName: 'ROUND_BAR.stp');
      // A narrow side panel, and a wide page: the header folds in the first.
      for (final width in <double>[340, 760]) {
        await _pumpViewer(tester, model, width: width);
        expect(tester.takeException(), isNull, reason: 'fits in $width');
        final texts = tester.widgetList<Text>(
          find.descendant(
            of: find.byType(Cad3dViewer),
            matching: find.byType(Text),
          ),
        );
        expect(texts.length, greaterThanOrEqualTo(8));
        for (final text in texts) {
          expect(
            text.style?.fontSize,
            greaterThanOrEqualTo(13),
            reason: '"${text.data}" at $width',
          );
        }
        double sizeOf(String words) =>
            tester.widget<Text>(find.text(words)).style!.fontSize!;
        // What says which part this is, and how big it is, stand out.
        expect(sizeOf('ROUND_BAR.stp'), greaterThanOrEqualTo(16));
        expect(sizeOf('25.4 × 25.4 × 50.8 mm'), greaterThanOrEqualTo(16));
        expect(sizeOf('3 faces · 3 edges'), greaterThanOrEqualTo(14));
        expect(sizeOf('Wire'), greaterThanOrEqualTo(13));
        // The buttons are all there, whichever way the header is laid out.
        for (final label in <String>['Iso', 'Top', 'Front', 'Wire']) {
          expect(find.text(label), findsOneWidget);
        }
        expect(find.byTooltip('Zoom in'), findsOneWidget);
        expect(find.byTooltip('Zoom out'), findsOneWidget);
        expect(find.byTooltip('Full screen'), findsOneWidget);
      }
    });

    testWidgets('what could not be drawn in full is said under the part', (
      tester,
    ) async {
      final model = _step(
        _perforatedSheet(36, 30),
        fileName: 'tube-plate.step',
      );
      await _pumpViewer(tester, model, width: 760);
      expect(find.textContaining('1086 faces · 3252 edges'), findsOneWidget);
      expect(find.textContaining('shown by their outlines'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('full screen and back, the part staying as it was turned', (
      tester,
    ) async {
      final model = _step(_plateWithHoleAp214, fileName: 'plate.step');
      final boundary = await _pumpViewer(tester, model);
      final canvas = find.byKey(_canvasKey);
      final open = find.byKey(const ValueKey<String>('cad-3d-fullscreen'));
      final leave = find.byKey(
        const ValueKey<String>('cad-3d-exit-fullscreen'),
      );
      expect(open, findsOneWidget);
      expect(leave, findsNothing);

      // Looking straight down the hole: paper shows through it.
      await tester.tap(find.text('Top'));
      await tester.pump();
      var picture = await _photograph(tester, boundary);
      expect(
        _isPaper(
          picture.at(picture.width ~/ 2, picture.height ~/ 2),
          blueprint: false,
        ),
        isTrue,
      );
      final (smallLeft, smallRight) = _extent(picture, blueprint: false);
      final small = smallRight - smallLeft;
      final inline = tester.getSize(canvas);

      // ── over the whole window ──────────────────────────────────────────
      await tester.tap(open);
      await tester.pumpAndSettle();
      expect(canvas, findsNWidgets(2), reason: 'the page is still under it');
      expect(find.text('Exit full screen'), findsOneWidget);
      expect(find.textContaining('Esc to go back'), findsOneWidget);
      expect(find.text('plate.step'), findsNWidgets(2));
      final window = tester.view.physicalSize / tester.view.devicePixelRatio;
      final full = tester.getSize(canvas.last);
      expect(full.width, greaterThan(window.width - 60));
      // All of the window but the header and the summary under the part.
      expect(full.height, greaterThan(window.height - 200));
      expect(full.height, greaterThan(inline.height * 1.5));

      // Still looking down the hole, and the part is larger with the canvas.
      picture = await _photograph(tester, boundary, canvas: canvas.last);
      expect(
        _isPaper(
          picture.at(picture.width ~/ 2, picture.height ~/ 2),
          blueprint: false,
        ),
        isTrue,
        reason: 'the view came along',
      );
      final (bigLeft, bigRight) = _extent(picture, blueprint: false);
      expect(bigRight - bigLeft, greaterThan(small * 1.5));

      // Turned here to the angled view, where the wall of the hole is what
      // the middle of the canvas looks at ...
      await tester.tap(find.text('Iso').last);
      await tester.pump();
      picture = await _photograph(tester, boundary, canvas: canvas.last);
      expect(
        _isFace(
          picture.at(picture.width ~/ 2, picture.height ~/ 2),
          blueprint: false,
        ),
        isTrue,
      );

      // ── and back with Esc ──────────────────────────────────────────────
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(canvas, findsOneWidget);
      expect(leave, findsNothing);
      expect(tester.getSize(canvas), inline);
      // ... and the small viewer looks the same way now.
      picture = await _photograph(tester, boundary);
      expect(
        _isFace(
          picture.at(picture.width ~/ 2, picture.height ~/ 2),
          blueprint: false,
        ),
        isTrue,
        reason: 'the view came back',
      );

      // The button leaves full screen as well as the key.
      await tester.tap(open);
      await tester.pumpAndSettle();
      expect(leave, findsOneWidget);
      await tester.tap(leave);
      await tester.pumpAndSettle();
      expect(canvas, findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('full screen on the blueprint', (tester) async {
      SoftErpTheme.usePalette(SoftErpPalette.dark);
      final model = _step(_plateWithHoleAp214, fileName: 'plate.step');
      final boundary = await _pumpViewer(tester, model);
      await tester.tap(find.byKey(const ValueKey<String>('cad-3d-fullscreen')));
      await tester.pumpAndSettle();
      final canvas = find.byKey(_canvasKey).last;
      final picture = await _photograph(tester, boundary, canvas: canvas);
      expect(_isPaper(picture.at(4, 4), blueprint: true), isTrue);
      expect(
        picture.count((b) => _isFace(b, blueprint: true)),
        greaterThan(20000),
      );
      expect(
        picture.count((b) => _isEdge(b, blueprint: true)),
        greaterThan(600),
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byKey(_canvasKey), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('the part can be moved, to bring a corner to the middle', (
      tester,
    ) async {
      final model = _step(_plateWithHoleAp214, fileName: 'plate.step');
      final boundary = await _pumpViewer(tester, model);
      final canvas = find.byKey(_canvasKey);
      await tester.tap(find.text('Top'));
      await tester.pump();
      var picture = await _photograph(tester, boundary);
      final (left, right) = _extent(picture, blueprint: false);
      final (top, bottom) = _extent(picture, blueprint: false, down: true);
      expect((left + right) / 2, closeTo(picture.width / 2, 2));

      // Shift held: a drag moves the part and does not turn it.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.drag(canvas, const Offset(70, 0));
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pump();
      picture = await _photograph(tester, boundary);
      final (movedLeft, movedRight) = _extent(picture, blueprint: false);
      expect(movedRight - movedLeft, closeTo(right - left, 2));
      // Less than the 70 of the drag by what the hand moves before it counts
      // as a drag at all.
      expect(movedLeft - left, inInclusiveRange(40, 72));

      // The right button moves it too, by as much as the mouse moves.
      final gesture = await tester.startGesture(
        tester.getCenter(canvas),
        kind: PointerDeviceKind.mouse,
        buttons: kSecondaryMouseButton,
      );
      await gesture.moveBy(const Offset(0, 30));
      await gesture.up();
      await tester.pump();
      picture = await _photograph(tester, boundary);
      final (movedTop, movedBottom) = _extent(
        picture,
        blueprint: false,
        down: true,
      );
      expect(movedTop - top, closeTo(30, 2));
      expect(movedBottom - movedTop, closeTo(bottom - top, 2));

      // A named view puts the part back in the middle.
      await tester.tap(find.text('Top'));
      await tester.pump();
      picture = await _photograph(tester, boundary);
      final (backLeft, backRight) = _extent(picture, blueprint: false);
      expect(backLeft, left);
      expect(backRight, right);
      expect(tester.takeException(), isNull);
    });
  });
}
