SWIFTC ?= swiftc
SWIFT_DSP_FLAGS ?= -O -whole-module-optimization
MODULE_CACHE ?= ../.build/native-module-cache
SWIFT_SOURCES := $(wildcard ../Sources/InzoneDSP/*.swift)
DEBUG_OBJECT ?= debug.o
OUTPUT ?= inzone_dsp.so

DSP_INPUTS := $(SWIFT_SOURCES) ../Sources/CLADSPA/include/header.h ../Sources/CLADSPA/module.modulemap Makefile
DSP_COMPILER = env -u CC -u CXX -u LD -u AR -u CFLAGS -u CXXFLAGS -u LDFLAGS "$(SWIFTC)" \
	-swift-version 6 -parse-as-library $(SWIFT_DSP_FLAGS) -enable-experimental-feature Embedded \
	-module-cache-path "$(MODULE_CACHE)" -I ../Sources/CLADSPA

.PHONY: all install
all: $(OUTPUT)

# Only the extra object can require AVX2. Keep the loader and fallback at the target baseline.
ifneq (,$(filter x86_64-%,$(shell $(CC) -dumpmachine)))
AVX2_OBJECT := $(OUTPUT).avx2.o
DISPATCH_FLAGS := -D INZONE_AVX2_DISPATCH

$(AVX2_OBJECT): $(DSP_INPUTS)
	@mkdir -p "$(@D)"
	$(DSP_COMPILER) -module-name InzoneDSPAVX2 -D INZONE_AVX2_VARIANT \
		-Xcc -mavx2 -Xcc -mtune=alderlake -Xfrontend -function-sections \
		-emit-object $(SWIFT_SOURCES) -o "$@.new"
	mv "$@.new" "$@"
endif

$(OUTPUT): $(DSP_INPUTS) $(DEBUG_OBJECT) $(AVX2_OBJECT) exports.map
	@mkdir -p "$(@D)"
	$(DSP_COMPILER) -module-name InzoneDSP $(DISPATCH_FLAGS) \
		-emit-library $(SWIFT_SOURCES) $(DEBUG_OBJECT) $(AVX2_OBJECT) -lm \
		-Xlinker --gc-sections -Xlinker --version-script=exports.map -Xlinker --exclude-libs=ALL \
		-Xlinker -z -Xlinker now -Xlinker -fini -Xlinker inzone_dsp_finalize \
		-o "$@.new"
	mv "$@.new" "$@"

$(DEBUG_OBJECT): debug.c ../Sources/CLADSPA/include/header.h
	@mkdir -p "$(@D)"
	$(CC) -O2 -fPIC -I ../Sources/CLADSPA/include -c debug.c -o $@

PLUGIN_HASH = $(shell sha256sum "$(OUTPUT)" 2>/dev/null | cut -c1-16)
install: $(OUTPUT)
	install -d $(DESTDIR)/usr/lib/ladspa
	install -m 0755 "$(OUTPUT)" $(DESTDIR)/usr/lib/ladspa/inzone_dsp_$(PLUGIN_HASH).so.new
	mv $(DESTDIR)/usr/lib/ladspa/inzone_dsp_$(PLUGIN_HASH).so.new $(DESTDIR)/usr/lib/ladspa/inzone_dsp_$(PLUGIN_HASH).so
