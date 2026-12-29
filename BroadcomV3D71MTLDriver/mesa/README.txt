From Mesa 26.3.2 (https://mesa3d.org), under the MIT license in LICENSE: how the GPU's commands are packed into bytes.

  cle/v3d_packet_v71_pack.h   as Mesa's build makes it from src/broadcom/cle/v3d_packet.xml, for V3D 7.1
  cle/v3d_packet_helpers.h    src/broadcom/cle/v3d_packet_helpers.h, unchanged
  util/bitpack_helpers.h      src/util/bitpack_helpers.h, unchanged

util/macros.h and util/u_math.h are not Mesa's: they are this driver's, with the few definitions that the three files above use of
Mesa's files of those names. Their assert() does not end the program: see util/macros.h.

tools/shaders.sh builds this Mesa in build/mesa; to take a newer one, copy the three files again from there.
