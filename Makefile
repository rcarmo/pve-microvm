PACKAGE = pve-microvm
VERSION := $(shell dpkg-parsechangelog -S Version 2>/dev/null | cut -d- -f1)

# Resolve once inside the shared helper before changing TMPDIR. On this host the
# local default is /workspace/tmp/pve-microvm. PROJECT_TMP_BASE or compatible
# PROJECT_TMP_ROOT override it; CI uses runner/original TMPDIR/system temp.
ENV_HELPER := bash tools/pve-microvm-env.sh --exec

.PHONY: test-profile all build install install-internal clean deb kernel test

all: build

build:
	@echo "Nothing to compile (kernel built separately via CI or kernel/build-kernel.sh)"

test:
	$(ENV_HELPER) tests bash tests/run-tests.sh

test-profile:
	$(ENV_HELPER) tests bash scripts/test-profile.sh

kernel:
	$(ENV_HELPER) kernel bash kernel/build-kernel.sh

install:
	$(ENV_HELPER) install $(MAKE) install-internal

install-internal:
	install -d "$(DESTDIR)/usr/share/pve-microvm/lib"
	install -m 755 tools/pve-microvm-patch "$(DESTDIR)/usr/share/pve-microvm/"
	install -m 644 tools/lib/finish-debian-policy.sh tools/lib/project-tmp.sh tools/lib/vm-safety.sh tools/lib/dispose-vm.pl "$(DESTDIR)/usr/share/pve-microvm/lib/"
	install -m 644 tools/pve-microvm-env.sh tools/MicroVM.pm "$(DESTDIR)/usr/share/pve-microvm/"
	install -m 755 tools/microvm-init tools/microvm-setup tools/microvm-guest-agent "$(DESTDIR)/usr/share/pve-microvm/"
	install -m 644 tools/microvm-guest-agent.service "$(DESTDIR)/usr/share/pve-microvm/"

	install -d "$(DESTDIR)/usr/bin"
	install -m 755 tools/pve-oci-import tools/pve-microvm-template tools/pve-microvm-share tools/pve-microvm-9p \
		tools/pve-microvm-ssh-agent tools/pve-microvm-run tools/pve-microvm-bench "$(DESTDIR)/usr/bin/"

	install -m 644 doc/microvm-defaults.conf doc/microvm-images.conf "$(DESTDIR)/usr/share/pve-microvm/"

	install -d "$(DESTDIR)/usr/lib/systemd/system"
	install -m 644 tools/pve-microvm-early.service "$(DESTDIR)/usr/lib/systemd/system/"

	if [ -f "$(PVE_MICROVM_KERNEL_DIR)/vmlinuz-microvm" ]; then \
		install -m 644 "$(PVE_MICROVM_KERNEL_DIR)/vmlinuz-microvm" "$(DESTDIR)/usr/share/pve-microvm/vmlinuz"; \
	fi
	if [ -f "$(PVE_MICROVM_KERNEL_DIR)/initrd-microvm" ]; then \
		install -m 644 "$(PVE_MICROVM_KERNEL_DIR)/initrd-microvm" "$(DESTDIR)/usr/share/pve-microvm/initrd"; \
	fi

	install -d "$(DESTDIR)/usr/share/pve-microvm/kernel"
	install -m 755 kernel/build-kernel.sh "$(DESTDIR)/usr/share/pve-microvm/kernel/"
	install -m 644 kernel/README.md kernel/base-x86_64-6.1.config kernel/pve-microvm-6.12.config \
		tests/landlock-smoke.c kernel/version kernel/pve-microvm-overlay.config \
		"$(DESTDIR)/usr/share/pve-microvm/kernel/"
	install -m 755 kernel/check-landlock.sh kernel/check-erofs.sh kernel/check-network.sh \
		kernel/check-apparmor.sh "$(DESTDIR)/usr/share/pve-microvm/kernel/"
	if [ -f "$(PVE_MICROVM_KERNEL_DIR)/kernel-config" ]; then \
		install -m 644 "$(PVE_MICROVM_KERNEL_DIR)/kernel-config" "$(DESTDIR)/usr/share/pve-microvm/kernel/build.config"; \
	fi

	install -d "$(DESTDIR)/usr/share/pve-microvm/ui"
	install -m 644 ui/pve-microvm.css ui/pve-microvm.js "$(DESTDIR)/usr/share/pve-microvm/ui/"

deb:
	$(ENV_HELPER) deb bash scripts/build-deb.sh

# Run only after jobs stop and retained reports are preserved.
clean:
	@test "$(CONFIRM_IDLE)" = yes || { echo 'Use make clean CONFIRM_IDLE=yes after stopping jobs'; exit 1; }
	$(ENV_HELPER) cleanup bash -c 'rm -rf "$$PROJECT_TMP_ROOT/cache" "$$PROJECT_TMP_ROOT/build" "$$PROJECT_TMP_ROOT/tests" "$$PROJECT_TMP_ROOT/logs" "$$PROJECT_TMP_ROOT/runs"'
