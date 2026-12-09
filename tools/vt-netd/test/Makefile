# Host bench for vt_net (runs on the build host).
CXX ?= g++
CXXFLAGS = -O1 -g -Wall -Wextra -DVT_NET_HOST -std=gnu++14
OUT ?= build

all: $(OUT)/vt_net_test $(OUT)/vt_ssu_test

$(OUT)/vt_net_test: vt_net_test.cpp ../vt_net.cpp ../vt_net.h ../vt_ssu.cpp ../vt_ssu.h
	mkdir -p $(OUT)
	$(CXX) $(CXXFLAGS) -o $@ vt_net_test.cpp ../vt_net.cpp ../vt_ssu.cpp -ldl -lpthread

$(OUT)/vt_ssu_test: vt_ssu_test.cpp ../vt_ssu.cpp ../vt_ssu.h
	mkdir -p $(OUT)
	$(CXX) $(CXXFLAGS) -o $@ vt_ssu_test.cpp ../vt_ssu.cpp

test: $(OUT)/vt_net_test $(OUT)/vt_ssu_test
	./$(OUT)/vt_ssu_test
	./run.sh $(OUT)
	./smoke.sh
	./ssu_loop.sh

clean:
	rm -rf $(OUT)

.PHONY: all test clean
