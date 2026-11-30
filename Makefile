.PHONY: deps build test clean

VERSION ?= 8.6.0
PLATFORM ?= macos
ARCH ?= $(shell uname -m | sed 's/amd64/x86_64/')

deps:
	PLATFORM=$(PLATFORM) ARCH=$(ARCH) ./scripts/build-deps.sh

build:
	DEPS=$(CURDIR)/.deps ./scripts/build-unix.sh $(PLATFORM) $(ARCH) $(VERSION)

test:
	@echo "packages are self-tested by scripts/build-unix.sh"

clean:
	rm -rf .deps .work .stage dist
	rm -f php-*.tar.gz php-*.zip php-*.sha256 SHA256SUMS
