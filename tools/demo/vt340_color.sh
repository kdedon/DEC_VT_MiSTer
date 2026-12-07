#!/bin/sh
# vt340_color.sh CAPTION (80 columns max): VT340 ReGIS, sixel and text with bold to ttyS1 (caption after the ReGIS erase)
T=/dev/ttyS1
p() { printf '%b' "$1" > $T; sleep 0.5; }
p '\033[2J\033[H'
p '\033P0pS(E)W(I3)P[100,100]V[400,100][400,300][100,300][100,100]P[250,200]C[+80]W(I1)P[500,150]V[700,350]T(S2)"VT340"W(I2)P[450,60]V[750,60]\033\\'
p "\033[1;1H\033[1m$1\033[0m\r\n"
p '\033[17;1HSixel:\r\n'
p '\033P0;1q#1;2;100;0;0#2;2;0;100;0#3;2;0;0;100#1!60~-#2!60~-#3!60~\033\\'   # P2=1: 0-pixels left alone (P2=0 erases the band)
p '\033[20;1HNormal text  \033[1mBold text\033[0m  \033[7mReverse\033[0m  \033[4mUnderline\033[0m\r\n'
p 'The quick brown fox jumps over the lazy dog. ABCDEFGHIJKLMNOPQRSTUVWXYZ\r\n'   # under 80 columns: no wrap
p '\033[1mWWWWWWWWWWMMMMMMMMMM##########@@@@@@@@@@\033[0m||||||||||..........::::::::::iiiiiii'   # no CR LF on the last row: no scroll
