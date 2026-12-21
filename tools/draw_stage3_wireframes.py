"""绘制阶段 3 低保真界面示意图；输出为人工构造的静态线框，不是运行截图。"""
from pathlib import Path

from PIL import Image, ImageDraw, ImageFont


OUT = Path(__file__).resolve().parents[1] / "docs" / "stage3-wireframes"
FONT_PATH = Path("C:/Windows/Fonts/msyh.ttc")
if not FONT_PATH.exists():
    FONT_PATH = Path("C:/Windows/Fonts/simhei.ttf")
FONTS = {size: ImageFont.truetype(str(FONT_PATH), size) for size in (18, 21, 24, 28, 32)}
INK = "#222b35"
MUTED = "#586673"
LINE = "#7e8993"
PAPER = "#ffffff"
PALE = "#f1f3f5"
ACCENT = "#e5eef6"


def text(draw, xy, value, size=21, fill=INK):
    draw.text(xy, value, font=FONTS[size], fill=fill)


def box(draw, rect, fill=PAPER, outline=LINE, width=2):
    draw.rectangle(rect, fill=fill, outline=outline, width=width)


def button(draw, rect, label, primary=False):
    box(draw, rect, ACCENT if primary else PAPER)
    x1, y1, x2, y2 = rect
    bounds = draw.textbbox((0, 0), label, font=FONTS[21])
    draw.text((x1 + (x2 - x1 - bounds[2]) / 2, y1 + (y2 - y1 - bounds[3]) / 2 - 3),
              label, font=FONTS[21], fill=INK)


def field(draw, x, y, label, value="", width=350):
    text(draw, (x, y), label, 21)
    box(draw, (x, y + 34, x + width, y + 76))
    text(draw, (x + 12, y + 40), value, 18, MUTED)


def table(draw, x, y, widths, headers, rows, row_height=52):
    right = x + sum(widths)
    box(draw, (x, y, right, y + row_height), PALE)
    top = y
    for row_index, row in enumerate([headers] + rows):
        left = x
        if row_index:
            box(draw, (x, top, right, top + row_height), ACCENT if row_index == 1 else PAPER)
        for width, value in zip(widths, row):
            text(draw, (left + 10, top + 12), value, 18, INK if row_index == 0 else MUTED)
            if left != x:
                draw.line((left, top, left, top + row_height), fill=LINE, width=1)
            left += width
        top += row_height
    return top


def base(title, active):
    image = Image.new("RGB", (1500, 1000), "#e9edf0")
    draw = ImageDraw.Draw(image)
    box(draw, (20, 20, 1480, 980), PAPER, INK, 3)
    box(draw, (20, 20, 1480, 92), PALE, INK, 2)
    text(draw, (44, 36), "高校图书馆  /  编目管理", 28)
    text(draw, (1050, 42), "低保真线框 · 仅用于设计", 21, MUTED)
    box(draw, (20, 92, 225, 930), "#f7f8f9", LINE)
    for i, item in enumerate(("书目编目", "馆藏维护", "馆藏检索", "统计分析")):
        y = 136 + i * 66
        if item == active:
            box(draw, (35, y - 9, 210, y + 41), ACCENT)
        text(draw, (52, y), item, 24)
    text(draw, (260, 112), title, 32)
    box(draw, (20, 930, 1480, 980), PALE, LINE)
    text(draw, (42, 942), "状态：准备就绪     |     示例数据仅用于说明布局", 18, MUTED)
    return image, draw


def catalog():
    image, draw = base("① 书目编目与 ISBN 输入", "书目编目")
    text(draw, (260, 170), "ISBN（文本框模拟扫码）", 21)
    box(draw, (260, 204, 790, 252))
    text(draw, (276, 214), "输入或扫描 ISBN", 18, MUTED)
    button(draw, (806, 204, 960, 252), "本地识别", True)
    text(draw, (978, 214), "未命中可手工填写", 18, MUTED)
    draw.line((260, 275, 1420, 275), fill=LINE, width=2)
    field(draw, 260, 300, "书名 *", "请输入题名", 500)
    field(draw, 790, 300, "作者", "请输入作者", 360)
    field(draw, 260, 400, "出版社", "请输入出版社", 500)
    field(draw, 790, 400, "出版日期", "YYYY-MM-DD", 360)
    field(draw, 260, 500, "分类 *", "选择分类 / 展开下拉树  v", 500)
    field(draw, 790, 500, "单价 *", "0.00 元", 360)
    text(draw, (1184, 300), "封面路径（拟议）", 21)
    box(draw, (1184, 342, 1385, 557), PALE)
    draw.line((1184, 342, 1385, 557), fill=LINE, width=2)
    draw.line((1385, 342, 1184, 557), fill=LINE, width=2)
    button(draw, (1184, 578, 1385, 624), "选择路径")
    text(draw, (260, 615), "内容简介（拟议）", 21)
    box(draw, (260, 650, 1150, 748))
    text(draw, (275, 665), "填写内容简介…", 18, MUTED)
    text(draw, (260, 782), "* 为必填；保存前检查 ISBN、分类和价格。", 18, MUTED)
    button(draw, (1040, 823, 1200, 873), "清空")
    button(draw, (1220, 823, 1385, 873), "保存书目", True)
    image.save(OUT / "01-书目编目线框.png")


def stock():
    image, draw = base("② 馆藏上架 / 移架 / 注销", "馆藏维护")
    field(draw, 260, 165, "筛选", "馆藏号 / ISBN", 325)
    field(draw, 605, 165, "状态", "全部状态  v", 210)
    field(draw, 835, 165, "分区", "全部分区  v", 210)
    button(draw, (1070, 199, 1210, 241), "查询", True)
    button(draw, (1230, 199, 1385, 241), "重置")
    text(draw, (260, 265), "馆藏列表（主表）", 24)
    button(draw, (260, 306, 405, 350), "新书上架", True)
    button(draw, (418, 306, 540, 350), "移架")
    button(draw, (553, 306, 675, 350), "下架注销")
    button(draw, (688, 306, 830, 350), "重新上架")
    button(draw, (850, 306, 930, 350), "首条")
    button(draw, (940, 306, 1020, 350), "上一条")
    button(draw, (1030, 306, 1110, 350), "下一条")
    button(draw, (1120, 306, 1200, 350), "末条")
    button(draw, (1220, 306, 1385, 350), "刷新")
    widths = [220, 190, 280, 145, 170, 120]
    table(draw, 260, 370, widths,
          ["馆藏号", "ISBN", "书名", "状态", "区-架-层", "热门区"],
          [["CP-示例-001", "ISBN-示例", "示例书目 A", "在架", "A-01-1", "否"],
           ["CP-示例-002", "ISBN-示例", "示例书目 B", "待上架", "—", "—"],
           ["CP-示例-003", "ISBN-示例", "示例书目 C", "借出", "—", "—"]])
    text(draw, (260, 600), "架位变动档案（子表：随当前单册切换）", 24)
    table(draw, 260, 646, [240, 175, 200, 200, 310],
          ["变动时间", "操作", "原架位", "目标架位", "经办与备注"],
          [["YYYY-MM-DD HH:MM", "上架", "—", "A-01-1", "采编员 / 新书"],
           ["YYYY-MM-DD HH:MM", "移架", "A-01-1", "A-02-1", "采编员 / 调整"]])
    text(draw, (260, 828), "选中单册后仅启用其状态允许的操作；注销前再次确认。", 18, MUTED)
    image.save(OUT / "02-馆藏维护线框.png")


def search():
    image, draw = base("③ 馆藏组合检索", "馆藏检索")
    field(draw, 260, 170, "关键词", "书名 / 作者 / 出版社 / ISBN", 405)
    field(draw, 685, 170, "分类", "全部分类 / 下拉树  v", 300)
    field(draw, 1005, 170, "排序", "按书名  v", 200)
    button(draw, (1225, 204, 1385, 246), "查询", True)
    text(draw, (260, 277), "查询结果", 24)
    text(draw, (1045, 281), "匹配总数：示例  |  页长：20 v", 18, MUTED)
    table(draw, 260, 320, [190, 260, 170, 190, 160, 155],
          ["ISBN", "书名", "作者", "出版社", "分类", "实时可借"],
          [["ISBN-示例 1", "示例书目 A", "示例作者", "示例出版社", "TP3", "2 / 5 册"],
           ["ISBN-示例 2", "示例书目 B", "示例作者", "示例出版社", "I247", "0 / 3 册"],
           ["ISBN-示例 3", "示例书目 C", "示例作者", "示例出版社", "O13", "1 / 2 册"],
           ["…", "…", "…", "…", "…", "…"]], 58)
    button(draw, (940, 710, 1060, 755), "上一页")
    text(draw, (1082, 721), "第 1 页", 21)
    button(draw, (1190, 710, 1310, 755), "下一页")
    text(draw, (260, 800), "空结果：显示“没有符合条件的书目”；条件改变后回到第一页。", 18, MUTED)
    image.save(OUT / "03-馆藏检索线框.png")


def reports():
    image, draw = base("④ 馆藏与流通统计分析", "统计分析")
    field(draw, 260, 170, "开始月份", "YYYY-MM", 230)
    field(draw, 505, 170, "结束月份", "YYYY-MM", 230)
    field(draw, 750, 170, "分类", "全部分类  v", 215)
    field(draw, 980, 170, "指标", "月借阅次数  v", 225)
    button(draw, (1225, 204, 1385, 246), "生成报表", True)
    text(draw, (260, 282), "统计表格", 24)
    text(draw, (844, 282), "统计图（示意）", 24)
    button(draw, (1120, 277, 1235, 318), "柱状图", True)
    button(draw, (1250, 277, 1365, 318), "折线图")
    table(draw, 260, 330, [130, 105, 130, 140],
          ["月份", "数量", "环比", "同比"],
          [["2025-01", "12", "—", "—"], ["2025-02", "8", "-33.3%", "—"],
           ["2025-03", "15", "+87.5%", "+25.0%"], ["2025-04", "10", "-33.3%", "—"]], 65)
    box(draw, (840, 330, 1385, 660))
    draw.line((895, 608, 1335, 608), fill=INK, width=2)
    draw.line((895, 608, 895, 378), fill=INK, width=2)
    for x, height, label in ((940, 140, "01"), (1040, 90, "02"), (1140, 190, "03"), (1240, 120, "04")):
        box(draw, (x, 608 - height, x + 50, 607), ACCENT, LINE)
        text(draw, (x + 12, 618), label, 18, MUTED)
    text(draw, (260, 715), "说明：无历史快照或基数为零时显示“—”；流通率需真实库存分母。", 18, MUTED)
    button(draw, (1025, 805, 1185, 855), "打印")
    button(draw, (1200, 805, 1385, 855), "导出（拟议）")
    image.save(OUT / "04-统计分析线框.png")


if __name__ == "__main__":
    OUT.mkdir(parents=True, exist_ok=True)
    catalog()
    stock()
    search()
    reports()
    print(f"已绘制 4 张低保真线框：{OUT}")
