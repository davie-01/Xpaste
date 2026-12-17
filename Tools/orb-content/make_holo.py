# 用 Blender 渲染“珠光流体球”的循环动画（自己的内容，只参考了效果，不用任何素材文件）。
#
# 做法：
#   形状：高细分的球，每帧用随时间变化的噪声沿法线推出起伏，球本身不转；噪声取样点沿圆周走整圈，所以首尾相接。
#         smooth：大的圆润起伏 + 一层柔和的褶（像揉过又被撑开的软胶）；folds：密集的带脊褶皱。
#   颜色：不贴色，是表面反射了一个“按方向变色”的环境——朝上、朝下、朝两侧反射到不同的颜色，
#         所以起伏一动，颜色就跟着面流动，这是珠光/全息感的来源。
#   边缘：缘上一圈略透 + 清漆层的细亮线，像半透明软胶的边。
#
# 用法：/Applications/Blender.app/Contents/MacOS/Blender -b --factory-startup -P Tools/orb-content/make_holo.py -- \
#        输出目录 [风格 smooth|folds] [配色 amber|brand|ref] [边长=384] [采样=96] [帧数=150] [只渲染这些帧，逗号分隔]
import math
import os
import sys

import bpy
from mathutils import Vector, noise

argv = sys.argv[sys.argv.index("--") + 1:] if "--" in sys.argv else []
out_dir = os.path.abspath(argv[0] if len(argv) > 0 else "build/orb-content/holo")
style = argv[1] if len(argv) > 1 else "smooth"
palette = argv[2] if len(argv) > 2 else "amber"
size = int(argv[3]) if len(argv) > 3 else 384
samples = int(argv[4]) if len(argv) > 4 else 96
frames = int(argv[5]) if len(argv) > 5 else 150
only = [int(x) for x in argv[6].split(",")] if len(argv) > 6 and argv[6] else list(range(frames))
os.makedirs(out_dir, exist_ok=True)

# ---- 可调参数 ----
if style == "folds":
    SWELL_AMP, SWELL_FREQ = 0.07, 1.6     # 大起伏
    CREASE_AMP, CREASE_FREQ = 0.10, 3.2   # 褶：越大褶越深，频率越高褶越密
    CREASE_SOFT = 0.0                     # 褶脊的圆润度（0 = 尖脊）
    ROUGHNESS = 0.22
else:
    # 2026-12-16 用户定的方案 B：缩小显示时褶不能太碎，褶宽一些、少一些
    SWELL_AMP, SWELL_FREQ = 0.07, 1.0
    CREASE_AMP, CREASE_FREQ = 0.10, 1.3
    CREASE_SOFT = 0.16
    ROUGHNESS = 0.34
FLOW = 0.9          # 每个循环噪声取样点走的圈半径，越大变形越快
TINT = (0.97, 0.96, 1.0)
METALLIC = 0.85     # 越大颜色越依赖反射（珠光感越强）
RIM_CLEAR = 0.22    # 边缘透明度
EXPOSURE = -0.15
PATCHES = 0.8       # 环境色块占比（0 = 纯渐变，1 = 纯色块）
PATCH_SCALE = 1.0   # 色块大小，越大色块越碎（方案 B：色块大一些）
PATCH_CONTRAST = 0.12  # 越小色块颜色越饱和、边界越清楚

# 环境颜色：沿 AXIS 方向从 0 到 1 取色（AXIS 指向的方向是 1）。
# 正面朝相机的面反射到的方向在两端中间，所以 0.5 附近的颜色就是球中间的主色调。
def hex_linear(h):
    """sRGB 十六进制色转成 Blender 节点用的线性颜色。"""
    def ch(c):
        c = c / 255.0
        return c / 12.92 if c <= 0.04045 else ((c + 0.055) / 1.055) ** 2.4
    return tuple(ch(int(h[i:i + 2], 16)) for i in (1, 3, 5))


if palette == "amber":
    # 用户给的色卡：深橙 → 橙 → 浅橙 → 琥珀黄 → 杏色 → 奶油色，位置按色卡上各段宽度的比例排。
    # 亮的一端朝左上（主光方向），深橙在右下且占比最小。
    AXIS = (-0.4, 1.0, 0.0)
    STOPS = [(0.0, hex_linear("#F18A0D")), (0.06, hex_linear("#F18A0D")), (0.17, hex_linear("#FCB52D")),
             (0.37, hex_linear("#FCC35D")), (0.54, hex_linear("#FED470")), (0.70, hex_linear("#FDD792")),
             (0.90, hex_linear("#F9E1BE")), (1.0, hex_linear("#F9E1BE"))]
    PATCH_CONTRAST, EXPOSURE, ROUGHNESS = 0.09, 0.05, 0.3
    TINT = hex_linear("#FFEEDA")  # 表面本身带点暖色，反射混色时不发灰
elif palette == "ref":
    AXIS = (0.0, 1.0, 0.0)  # 上下
    STOPS = [(0.0, (0.42, 0.36, 0.90)), (0.22, (0.70, 0.58, 0.95)), (0.40, (0.98, 0.72, 0.90)),
             (0.52, (0.97, 0.95, 1.0)), (0.66, (0.45, 0.72, 1.0)), (1.0, (0.50, 0.88, 1.0))]
else:
    # XPaste 图标：左下品红 → 中间淡紫白 → 右上淡青
    AXIS = (0.85, 0.5, 0.0)
    STOPS = [(0.0, (0.95, 0.28, 0.82)), (0.20, (0.86, 0.46, 0.93)), (0.36, (0.70, 0.60, 0.98)), (0.44, (0.82, 0.76, 1.0)),
             (0.52, (0.96, 0.95, 1.0)), (0.66, (0.60, 0.80, 1.0)), (1.0, (0.50, 0.90, 0.97))]

COAT = 0.5
KEY_POWER = 110

# 出方案时不改默认值：环境变量 HOLO_SET="CREASE_FREQ=1.3,PATCH_SCALE=1.0" 覆盖上面任意数值参数。
for item in filter(None, os.environ.get("HOLO_SET", "").split(",")):
    name, value = item.split("=")
    assert name in globals(), name
    globals()[name] = float(value)
    print("HOLO_SET", name, value)

bpy.ops.wm.read_factory_settings(use_empty=True)
scene = bpy.context.scene
scene.render.engine = "CYCLES"
prefs = bpy.context.preferences.addons["cycles"].preferences
prefs.compute_device_type = "METAL"
prefs.get_devices()
for d in prefs.devices:
    d.use = d.type == "METAL"
scene.cycles.device = "GPU"
scene.cycles.samples = samples
scene.cycles.use_denoising = True
scene.render.resolution_x = size
scene.render.resolution_y = size
scene.render.film_transparent = True
scene.render.image_settings.file_format = "PNG"
scene.render.image_settings.color_mode = "RGBA"
scene.view_settings.view_transform = "Standard"
scene.view_settings.look = "None"
scene.view_settings.exposure = EXPOSURE


def fill_ramp(ramp_node, stops):
    cr = ramp_node.color_ramp
    cr.interpolation = "B_SPLINE"
    cr.elements[0].position, cr.elements[0].color = stops[0][0], (*stops[0][1], 1)
    cr.elements[1].position, cr.elements[1].color = stops[-1][0], (*stops[-1][1], 1)
    for pos, col in stops[1:-1]:
        cr.elements.new(pos).color = (*col, 1)


# 环境：按方向变色。相机沿 -Z 看，画面上方是 +Y，右方是 +X。
world = bpy.data.worlds.new("Holo")
scene.world = world
world.use_nodes = True
wn, wl = world.node_tree.nodes, world.node_tree.links
bg = wn["Background"]
coord = wn.new("ShaderNodeTexCoord")
dot = wn.new("ShaderNodeVectorMath")
dot.operation = "DOT_PRODUCT"
dot.inputs[1].default_value = Vector(AXIS).normalized()
to01 = wn.new("ShaderNodeMapRange")
to01.inputs["From Min"].default_value = -1.0
to01.inputs["From Max"].default_value = 1.0
ramp = wn.new("ShaderNodeValToRGB")
fill_ramp(ramp, STOPS)
wl.new(coord.outputs["Generated"], dot.inputs[0])
wl.new(dot.outputs["Value"], to01.inputs["Value"])
# 环境里散布色块：按方向取噪声，再和渐变按 PATCHES 混合，起伏面朝向稍一变就反射到另一种颜色
wnoise = wn.new("ShaderNodeTexNoise")
wnoise.inputs["Scale"].default_value = PATCH_SCALE
wnoise.inputs["Detail"].default_value = 1.0
wl.new(coord.outputs["Generated"], wnoise.inputs["Vector"])
stretch = wn.new("ShaderNodeMapRange")
stretch.inputs["From Min"].default_value = 0.5 - PATCH_CONTRAST
stretch.inputs["From Max"].default_value = 0.5 + PATCH_CONTRAST
wl.new(wnoise.outputs["Fac"], stretch.inputs["Value"])
blend = wn.new("ShaderNodeMix")
blend.data_type = "FLOAT"
blend.inputs["Factor"].default_value = PATCHES
wl.new(to01.outputs["Result"], blend.inputs["A"])
wl.new(stretch.outputs["Result"], blend.inputs["B"])
wl.new(blend.outputs["Result"], ramp.inputs["Fac"])
wl.new(ramp.outputs["Color"], bg.inputs["Color"])
bg.inputs["Strength"].default_value = 1.0

cam_data = bpy.data.cameras.new("Cam")
cam_data.type = "ORTHO"
cam_data.ortho_scale = 2.9
cam = bpy.data.objects.new("Cam", cam_data)
cam.location = (0, 0, 10)
scene.collection.objects.link(cam)
scene.camera = cam

# 一块很大的柔光从左上方打来，给出大面积柔和的白色高光。
key = bpy.data.lights.new("Key", "AREA")
key.shape = "DISK"
key.size = 7.0
key.energy = KEY_POWER
key_obj = bpy.data.objects.new("Key", key)
key_obj.location = (-3.0, 3.2, 4.0)
key_obj.rotation_euler = (-Vector(key_obj.location)).to_track_quat("-Z", "Y").to_euler()
scene.collection.objects.link(key_obj)

bpy.ops.mesh.primitive_ico_sphere_add(subdivisions=7, radius=1.0)
blob = bpy.context.active_object
try:
    blob.data.shade_smooth()
except AttributeError:
    bpy.ops.object.shade_smooth()
rest = [v.co.copy() for v in blob.data.vertices]

mat = bpy.data.materials.new("Holo")
mat.use_nodes = True
nodes, links = mat.node_tree.nodes, mat.node_tree.links
out = nodes["Material Output"]
bsdf = nodes["Principled BSDF"]
bsdf.inputs["Base Color"].default_value = (*TINT, 1)
bsdf.inputs["Metallic"].default_value = METALLIC
bsdf.inputs["Roughness"].default_value = ROUGHNESS
bsdf.inputs["Coat Weight"].default_value = COAT
bsdf.inputs["Coat Roughness"].default_value = 0.04
# 边缘略透：越接近轮廓越透一点
edge = nodes.new("ShaderNodeLayerWeight")
edge.inputs["Blend"].default_value = 0.15
clear = nodes.new("ShaderNodeMath")
clear.operation = "MULTIPLY"
clear.inputs[1].default_value = RIM_CLEAR
links.new(edge.outputs["Fresnel"], clear.inputs[0])
transparent = nodes.new("ShaderNodeBsdfTransparent")
mix = nodes.new("ShaderNodeMixShader")
links.new(clear.outputs["Value"], mix.inputs["Fac"])
links.new(bsdf.outputs["BSDF"], mix.inputs[1])
links.new(transparent.outputs["BSDF"], mix.inputs[2])
links.new(mix.outputs["Shader"], out.inputs["Surface"])
blob.data.materials.append(mat)


def loop_offset(t, radius, phase):
    a = 2 * math.pi * t + phase
    return Vector((radius * math.cos(a), radius * math.sin(a), 0.6 * radius * math.sin(a + 1.3)))


def shape(frame):
    t = frame / frames
    o1 = loop_offset(t, FLOW, 0.0) + Vector((3.1, -1.7, 0.4))
    o2 = loop_offset(t, FLOW * 0.8, 2.1) + Vector((-5.3, 2.2, 7.7))
    for v, n in zip(blob.data.vertices, rest):
        swell = SWELL_AMP * noise.noise(n * SWELL_FREQ + o1)
        # 褶：噪声过零处形成脊，CREASE_SOFT 把脊顶磨圆
        z = noise.noise(n * CREASE_FREQ + o2)
        ridge = 1.0 - math.sqrt(z * z + CREASE_SOFT * CREASE_SOFT)
        crease = CREASE_AMP * (ridge * ridge - 0.45)
        v.co = n * (1.0 + swell + crease)
    blob.data.update()


for frame in only:
    shape(frame)
    scene.render.filepath = os.path.join(out_dir, "frame_%03d.png" % frame)
    bpy.ops.render.render(write_still=True)
    print("ORB_FRAME_DONE", frame, flush=True)
