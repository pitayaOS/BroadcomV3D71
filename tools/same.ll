; Copyright 2026 Alex Garcia
; SPDX-License-Identifier: Apache-2.0
;
; same.ll: a module of our own in the form of Metal's, for tools/same.py: one word of it is changed at a time
source_filename = "same"
target datalayout = "e-p:64:64:64-i1:8:8-i8:8:8-i16:16:16-i32:32:32-i64:64:64-f32:32:32-f64:64:64-n8:16:32"
target triple = "air64_v28-apple-macosx26.5.0"

%struct.Row = type { [2 x i32], float }

@table = internal unnamed_addr addrspace(2) constant [2 x i32] [i32 26, i32 5], align 4
@rows = internal addrspace(2) constant [2 x %struct.Row] [%struct.Row { [2 x i32] [i32 1, i32 2], float 5.000000e-01 }, %struct.Row { [2 x i32] zeroinitializer, float 2.000000e+00 }], align 4

define void @same(ptr addrspace(1) nocapture noundef writeonly "air-buffer-no-alias" %to, ptr addrspace(1) nocapture noundef readonly %from, i32 noundef %i) local_unnamed_addr #0 {
entry:
  %wide = zext i32 %i to i64
  %at = getelementptr inbounds float, ptr addrspace(1) %from, i64 %wide
  %a = load float, ptr addrspace(1) %at, align 4, !tbaa !20
  %b = fmul fast float %a, 1.500000e+00
  %c = tail call fast float @air.sin.f32(float %b) #1
  %low = icmp ult i32 %i, 7
  br i1 %low, label %less, label %more

less:
  %d = fsub float %c, %a
  switch i32 %i, label %end [
    i32 1, label %more
    i32 5, label %end
  ]

more:
  %m = phi float [ %c, %entry ], [ %d, %less ]
  %n = add nsw i32 %i, 3
  %k = and i32 %n, 1
  %kw = zext i32 %k to i64
  %tp = getelementptr inbounds [2 x i32], ptr addrspace(2) @table, i64 0, i64 %kw
  %t = load i32, ptr addrspace(2) %tp, align 4
  %tf = uitofp i32 %t to float
  %rp = getelementptr inbounds [2 x %struct.Row], ptr addrspace(2) @rows, i64 0, i64 %kw, i32 1
  %r = load float, ptr addrspace(2) %rp, align 4
  %s = select i1 %low, float %tf, float %r
  %u = fadd float %m, %s
  br label %end

end:
  %e = phi float [ %d, %less ], [ %d, %less ], [ %u, %more ]
  %v0 = insertelement <2 x float> undef, float %e, i32 0
  %v = shufflevector <2 x float> %v0, <2 x float> undef, <2 x i32> zeroinitializer
  %x = extractelement <2 x float> %v, i32 1
  store i8 0, ptr addrspace(1) %to, align 1
  store i16 0, ptr addrspace(1) %to, align 1
  store float %x, ptr addrspace(1) %to, align 4, !tbaa !20
  ret void
}

declare void @not.called(i8, i16)

declare float @air.sin.f32(float) local_unnamed_addr #1

attributes #0 = { nounwind "frame-pointer"="all" "no-nans-fp-math"="true" }
attributes #1 = { nounwind readnone }

!llvm.module.flags = !{!0, !1, !2}
!llvm.ident = !{!3, !3}
!air.version = !{!4}
!air.language_version = !{!5}
!air.compile_options = !{!6}
!air.source_file_name = !{!7}
!air.kernel = !{!8}
!air.signature = !{!14}

!0 = !{i32 2, !"SDK Version", [2 x i32] [i32 26, i32 5]}
!1 = !{i32 1, !"wchar_size", i32 4}
!2 = !{i32 7, !"air.max_samplers", i32 16}
!3 = !{!"Apple metal version 32023.884 (metalfe-32023.884)"}
!4 = !{i32 2, i32 8, i32 0}
!5 = !{!"Metal", i32 4, i32 0, i32 0}
!6 = !{!"air.compile.fast_math_enable"}
!7 = !{!"/a/place/of/same.metal"}
!8 = !{ptr @same, !9, !10}
!9 = !{}
!10 = !{!11, !12, !13}
!11 = !{i32 0, !"air.buffer", !"air.location_index", i32 0, i32 1, !"air.write", !"air.arg_name", !"to"}
!12 = !{i32 1, !"air.buffer", !"air.location_index", i32 1, i32 1, !"air.read", !"air.arg_name", !"from"}
!13 = !{i32 2, !"air.thread_position_in_grid", !"air.arg_type_name", !"uint", !"air.arg_name", !"i"}
!14 = !{!"air.stitching_modules_signature", !15, !16}
!15 = !{!"air.linked_constants_signature", !17, !18}
!16 = !{!17, !19}
!17 = !{!"air.module_signature", !"00112233445566778899AABBCCDDEEFF00112233445566778899AABBCCDDEEFF"}
!18 = !{i32 3, !"uint", i32 3}
!19 = !{!"air.module_signature", !"FF112233445566778899AABBCCDDEEFF00112233445566778899AABBCCDDEEFF"}
!20 = !{!21, !21, i64 0}
!21 = !{!"float", !22, i64 0}
!22 = !{!"omnipotent char", !23, i64 0}
!23 = !{!"Simple C++ TBAA"}
