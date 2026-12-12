.PHONY: test run run-fennel

test:
	lua test.lua
	luajit test.lua

run:
	luajit main.lua --port 7888

run-fennel:
	luajit main.lua --port 7888 -f
