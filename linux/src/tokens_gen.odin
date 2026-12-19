// Made by design/tokens.clj from design/tokens.edn: do not edit.
// bb design/tokens.clj writes it again; CI checks it is up to date.
package iris

Tokens :: struct {
	window: [4]f32,
	bar: [4]f32,
	card: [4]f32,
	sunken: [4]f32,
	line: [4]f32,
	page: [4]f32,
	strong: [4]f32,
	normal: [4]f32,
	soft: [4]f32,
	faint: [4]f32,
	window_alpha: f32,
	card_alpha: f32,
}

TOKENS :: Tokens{
	window = {0.9569, 0.9569, 0.9608, 1.0000},
	bar = {0.9804, 0.9804, 0.9804, 1.0000},
	card = {1.0000, 1.0000, 1.0000, 1.0000},
	sunken = {0.9255, 0.9255, 0.9333, 1.0000},
	line = {0.8941, 0.8941, 0.9059, 1.0000},
	page = {1.0000, 1.0000, 1.0000, 1.0000},
	strong = {0.0941, 0.0941, 0.1059, 1.0000},
	normal = {0.2471, 0.2471, 0.2745, 1.0000},
	soft = {0.4431, 0.4431, 0.4784, 1.0000},
	faint = {0.6314, 0.6314, 0.6667, 1.0000},
	window_alpha = 0.8200,
	card_alpha = 0.9200,
}

Accent :: struct {
	id, name: string,
	base, soft, strong: [4]f32,
}

@(rodata) ACCENTS := [7]Accent{
	{id = "purple", name = "Purple", base = {0.4863, 0.2275, 0.9294, 1.0000}, soft = {0.9294, 0.9137, 0.9961, 1.0000}, strong = {0.3569, 0.1294, 0.7137, 1.0000}},
	{id = "blue", name = "Blue", base = {0.1451, 0.3882, 0.9216, 1.0000}, soft = {0.8588, 0.9176, 0.9961, 1.0000}, strong = {0.1176, 0.2510, 0.6863, 1.0000}},
	{id = "teal", name = "Teal", base = {0.0510, 0.5804, 0.5333, 1.0000}, soft = {0.8000, 0.9843, 0.9451, 1.0000}, strong = {0.0667, 0.3686, 0.3490, 1.0000}},
	{id = "green", name = "Green", base = {0.0863, 0.6392, 0.2902, 1.0000}, soft = {0.8627, 0.9882, 0.9059, 1.0000}, strong = {0.0863, 0.3961, 0.2039, 1.0000}},
	{id = "amber", name = "Amber", base = {0.8510, 0.4667, 0.0235, 1.0000}, soft = {0.9961, 0.9529, 0.7804, 1.0000}, strong = {0.5725, 0.2510, 0.0549, 1.0000}},
	{id = "rose", name = "Rose", base = {0.8824, 0.1137, 0.2824, 1.0000}, soft = {1.0000, 0.8941, 0.9020, 1.0000}, strong = {0.6235, 0.0706, 0.2235, 1.0000}},
	{id = "graphite", name = "Graphite", base = {0.2471, 0.2471, 0.2745, 1.0000}, soft = {0.8941, 0.8941, 0.9059, 1.0000}, strong = {0.0941, 0.0941, 0.1059, 1.0000}},
}

@(rodata) CONTAINER_COLORS := [8]string{"#3b82f6", "#f59e0b", "#ec4899", "#10b981", "#8b5cf6", "#ef4444", "#06b6d4", "#84cc16"}
PRIVATE_COLOR :: [4]f32{0.3216, 0.3216, 0.3569, 1.0000}
TEMPORARY_COLOR :: [4]f32{0.6314, 0.6314, 0.6667, 1.0000}

RADIUS_WINDOW :: f32(14)
RADIUS_PAGE :: f32(12)
RADIUS_TAB :: f32(10)
RADIUS_FIELD :: f32(10)
RADIUS_MENU :: f32(12)
RADIUS_BUTTON :: f32(8)

MOTION_FAST :: f64(0.12)
MOTION_NORMAL :: f64(0.22)
MOTION_SLOW :: f64(0.38)

FONT_FAMILY :: "Space Grotesk"
FONT_UI :: f32(13)
FONT_SMALL :: f32(11.5)
FONT_TITLE :: f32(22)
