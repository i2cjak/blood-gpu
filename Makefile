NVCC ?= $(CURDIR)/.local/sdk/nvidia/cu13/bin/nvcc
FLAGS = -std=c++17 -arch=sm_120 -O2 -Xcompiler=-Wall
build/blood-gpu: build/front.o build/compiler.o build/deriver.o
	$(NVCC) $(FLAGS) $^ -o $@
build/%.o: src/%.cu src/*.cuh
	mkdir -p build
	$(NVCC) $(FLAGS) -c $< -o $@
test: build/blood-gpu
	python3 verify.py
bench: build/blood-gpu
	python3 verify.py --bench

.PHONY: resources gate guard wide scopes
gate:
	python3 bench/gate.py
resources:
	python3 bench/resources.py "$(NVCC)" $(FLAGS)
# Not part of the gate: guard builds the compiler twice more.
guard:
	python3 tests/guard.py "$(NVCC)" $(FLAGS)
scopes: build/blood-gpu
	bench/gpu.sh check python3 tests/random_scopes.py --oracle 40
wide: build/blood-gpu
	bench/gpu.sh check python3 tests/wide.py
