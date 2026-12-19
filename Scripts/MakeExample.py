"""Rebuild the original, offline practice note. Only needed when editing the example."""
import json
from reportlab.pdfgen.canvas import Canvas
from reportlab.lib.colors import HexColor
from reportlab.lib.utils import simpleSplit

paper = Canvas('Resources/Example.pdf', pagesize=(540, 724))
title = 'What Gets Lost in Average Pooling?'
paper.setTitle(title)
paper.setAuthor('AI4Paper')
ink, muted, blue, line = '#17213A', '#556481', '#4258C9', '#D4DCED'
pages = []

def text(x, y, msg, font='Helvetica', size=11, color=ink):
    paper.setFillColor(HexColor(color))
    paper.setFont(font, size)
    paper.drawString(x, y, msg)

def record(en, zh):
    pages[-1].append(dict(original=en, translation=zh))

def start(n):
    pages.append([])
    text(47, 678, 'AI4PAPER    /    READING NOTES', 'Helvetica-Bold', 9, blue)
    text(376, 678, 'VISUAL REPRESENTATION', 'Helvetica', 8.8, muted)
    paper.setStrokeColor(HexColor(line))
    paper.line(47, 665, 493, 665)
    paper.line(47, 50, 493, 50)
    text(47, 30, 'AI4Paper     /     Illustrative example', 'Helvetica', 9, muted)
    text(460, 30, f'0{n} / 02', 'Helvetica', 9, muted)

def para(y, original, translation, heading=False):
    record(original, translation)
    for line_text in simpleSplit(original, 'Times-Roman', 14, 444):
        text(47, y, line_text, 'Times-Bold' if heading else 'Times-Roman', 17 if heading else 14)
        y -= 19
    return y

start(1)
text(47, 616, title, 'Times-Bold', 27)
record(title, '平均池化丢失了什么？')
text(47, 590, 'A two-grid thought experiment', 'Times-Italic', 15, muted)
record('A two-grid thought experiment', '用两个网格做一次思想实验')
para(550, 'Abstract', '摘要', True)
para(526, 'A single number can summarize how strongly a feature responds across an image. Can that number also tell us where the feature appeared? We construct two feature maps that differ at every position yet have exactly the same spatial average.', '一个数可以概括某个特征在整张图像上的响应强度。它还能告诉我们特征出现在哪里吗？我们构造了两张特征图，两者在每个位置上的取值都不同，空间平均值却完全相同。')
paper.setFillColor(HexColor('#F1F5FD'))
paper.roundRect(47, 287, 446, 151, 10, fill=1, stroke=0)
for x, flip, label in [(74, False, 'Map A'), (235, True, 'Map B')]:
    for r in range(4):
        for c in range(4):
            active = ((r + c) % 2 == 0) ^ flip
            paper.setFillColor(HexColor('#5166D9' if active else '#D4DEF9'))
            paper.roundRect(x+c*25, 318+r*25, 22, 22, 3.2, fill=1, stroke=0)
    text(x+31, 300, label, 'Helvetica-Bold', 10, muted)
text(194, 360, '&', 'Helvetica', 22, muted)
paper.setStrokeColor(HexColor(muted))
paper.setLineWidth(1.4)
paper.line(352,367,382,367)
paper.line(376,373,382,367)
paper.line(376,361,382,367)
paper.setFillColor(HexColor('#D6EEE8'))
paper.circle(433,366,34,fill=1,stroke=0)
text(413, 359, '0.5', 'Helvetica-Bold', 24, '#126C61')
text(402, 300, 'Same mean', 'Helvetica-Bold', 10, muted)
caption = 'Figure 1. Dark cells are 1 and light cells are 0. Both maps have eight of each.'
text(47, 268, caption, 'Times-Italic', 12, muted)
record(caption, '图 1　深色格子的值为 1，浅色格子的值为 0。每张图都各有八个深色格子和八个浅色格子。')
para(223, '1   A collision in the representation', '1　两种输入得到同一个表示', True)
para(198, 'Consider a 4 by 4 checkerboard. In map A the top-left cell is active. In map B every cell is inverted. The mean is 8 / 16 = 0.5 in both cases. Once only the mean is kept, a reader cannot determine which map produced it.', '想象一个 4 × 4 的棋盘。图 A 左上角的格子处于激活状态，图 B 则把所有格子的状态反转。两张图的平均值都是 8 / 16 = 0.5。只保留平均值后，就无法判断输入是哪张图。')
para(115, 'The answer depends on the question. Counting active cells is still possible if we know the grid size. Locating the active cells requires more information.', '能否回答取决于具体问题。已知网格大小时，仍能推算激活了多少个格子。要定位这些格子，还需要额外信息。')
paper.showPage()
start(2)
para(616, '2   Can a better reader recover the detail?', '2　更强的读取器能找回细节吗？', True)
para(585, 'Suppose the input is map A or map B with equal probability. A classifier receives only the spatial mean and must predict whether the top-left cell is active. The input to the classifier is always 0.5, but the correct label changes with the map.', '假设图 A 和图 B 出现的概率相同。分类器只能拿到空间平均值，它需要预测左上角的格子是否激活。分类器收到的输入永远是 0.5，正确标签却随输入图而变。')
para(488, 'No decision rule using only that number can exceed 50% expected accuracy on this balanced pair. A larger classifier cannot recover the missing bit. The limitation follows directly from the identical inputs.', '在这个均衡的二选一问题中，只依赖该数值的决策规则，其期望准确率最多为 50%。增大分类器也无法恢复丢失的那一比特信息。这个上限来自完全相同的输入。')
para(386, '3   A simple control', '3　一个简单的对照', True)
para(356, 'Now give the reader the original grid with position labels. Reading the first cell is enough to answer the same question perfectly. If a learned reader still fails on the full grid, we should check the training procedure and the way the reader uses position.', '现在让读取器拿到带有位置标记的原始网格。只看第一个格子就能完全答对同一问题。如果训练出的读取器面对完整网格仍然失败，就值得检查训练过程和它利用位置的方式。')
para(245, '4   Limits of the example', '4　例子的适用范围', True)
para(214, 'This construction concerns averaging a fixed, single-channel grid. A learned encoder could first encode positions into different channels. In that case the average of each channel might retain useful spatial cues.', '这里讨论的是对固定的单通道网格求平均。训练得到的编码器可以预先把位置信息写进不同通道。此时，各通道的均值仍可能保留有用的空间线索。')
para(128, 'To test a real encoder, hold the task and data constant and compare what can be decoded before and after pooling. A weak result with one reader alone cannot prove that the information is absent.', '测试真实编码器时，可以固定任务和数据，对比池化前后能解码出什么。仅凭一个读取器表现不佳，无法证明信息已经丢失。')
paper.save()
with open('Resources/Example.json', 'w') as out:
    json.dump(pages, out, ensure_ascii=False, indent=2)
