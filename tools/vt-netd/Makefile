# vt-netd: ARM build for the MiSTer (default) and a host build for testing.
#   make              ARM binary ./vt-netd (CROSS defaults to the ~/arm/gcc toolchain)
#   make host         host binary build/vt-netd-host
#   make test         host bench (test/)
CROSS ?= $(HOME)/arm/gcc/bin/arm-none-linux-gnueabihf-
CXXFLAGS = -O2 -Wall -Wextra -std=gnu++14 -fno-exceptions -fno-rtti
SRC = vt_netd.cpp vt_net.cpp vt_ssu.cpp
HDR = vt_net.h vt_ssu.h

all: vt-netd

vt-netd: $(SRC) $(HDR)
	$(CROSS)g++ $(CXXFLAGS) -o $@ $(SRC) -static-libstdc++ -static-libgcc -ldl -lpthread
	$(CROSS)strip $@

host: build/vt-netd-host

build/vt-netd-host: $(SRC) $(HDR)
	mkdir -p build
	g++ $(CXXFLAGS) -g -o $@ $(SRC) -ldl -lpthread

test:
	$(MAKE) -C test test

clean:
	rm -rf vt-netd build test/build

.PHONY: all host test clean
