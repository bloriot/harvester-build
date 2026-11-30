# ============================================================================
# Harvester Image Builder
# ============================================================================

# --- Configuration ---
# Set to 'true' to inject the Ironic hook.
# Default is 'false' (Standard Harvester build).
PATCH_IRONIC ?= false

VERSION    ?= v1.9.1
ARCH       ?= amd64
BOOT_MODE  ?= efi
FORMAT     ?= qcow2

# Set to 'true' to build SUSE Virtualization (Prime) instead of community Harvester.
# The download location is customer-only and is NOT stored in this repository:
# provide it with the PRIME_BASE_URL environment variable (see README).
PRIME      ?= false
export PRIME_BASE_URL

# Optional VM overrides for the installer (empty = build-raw-image.sh defaults)
CPUS       ?=
MEMORY     ?=
DISK_SIZE  ?=
LOG_DIR    ?= logs
INSTALL_TIMEOUT ?= 3600

# --- Product selection ---
ifeq ($(PRIME),true)
PRODUCT       := suse-virtualization
PRODUCT_LABEL := SUSE Virtualization (Prime)
STAGING_DIR   := build-staging-prime-$(VERSION)
else
PRODUCT       := harvester
PRODUCT_LABEL := Harvester
STAGING_DIR   := build-staging-$(VERSION)
endif

# --- Paths & Directories ---
DOWNLOAD_DIR := $(PRODUCT)-$(VERSION)-artifacts

# --- Filenames ---
ISO_NAME     := $(PRODUCT)-$(VERSION)-$(ARCH).iso
KERNEL_NAME  := $(PRODUCT)-$(VERSION)-vmlinuz-$(ARCH)
INITRD_NAME  := $(PRODUCT)-$(VERSION)-initrd-$(ARCH)
# raw-zst is produced by build-raw-image.sh as "<name>.raw.zst"
FINAL_EXT    := $(if $(filter raw-zst,$(FORMAT)),raw.zst,$(FORMAT))
FINAL_IMAGE  := $(STAGING_DIR)/$(PRODUCT)-$(VERSION)-$(ARCH).$(FINAL_EXT)

# --- Scripts ---
SCRIPT_DOWNLOAD     := ./download-harvester-artefacts.sh
SCRIPT_PATCH        := ./ironic-patch/patch_harvester_iso_ironic_hook.sh
SCRIPT_BUILD        := ./build-raw-image.sh
SCRIPT_PATCH_DEVICE := ./misc/patch_qcow2_remove_install_device.sh

# --- Prerequisites ---
# Added guestmount to ensure libguestfs-tools is installed
REQUIRED_TOOLS := curl xorriso unsquashfs mksquashfs qemu-img qemu-system-x86_64 guestmount

# ============================================================================
# Targets
# ============================================================================

.PHONY: all help clean download prepare-iso image check-deps

all: check-deps image
	@echo "✅ Build Complete. Final image available at: $(FINAL_IMAGE)"
	@echo "   Checksum: $(FINAL_IMAGE).sha512"

# 0. Check Prerequisites
check-deps:
	@echo "🔍 Checking system prerequisites..."
	@$(foreach tool,$(REQUIRED_TOOLS),\
		if ! command -v $(tool) > /dev/null; then \
			echo "❌ Error: '$(tool)' is missing."; \
			exit 1; \
		fi;)
	@echo "✅ All required tools are installed."

# 1. Download Artifacts
download: check-deps $(DOWNLOAD_DIR)/$(ISO_NAME)

$(DOWNLOAD_DIR)/$(ISO_NAME):
	@echo "📥 Step 1: Downloading $(PRODUCT_LABEL) Artifacts ($(VERSION))..."
	@if [ "$(PRIME)" = "true" ]; then \
		if [ -z "$$PRIME_BASE_URL" ]; then \
			echo "❌ Error: PRIME=true needs the PRIME_BASE_URL environment variable (see README)."; \
			echo "   Alternatively, place the artifacts in ./$(DOWNLOAD_DIR)/ yourself."; \
			exit 1; \
		fi; \
		PRODUCT=$(PRODUCT) BASE_URL="$$PRIME_BASE_URL" bash $(SCRIPT_DOWNLOAD) $(VERSION); \
	else \
		bash $(SCRIPT_DOWNLOAD) $(VERSION); \
	fi

# 2. Prepare Staging ISO (Patched OR Original)
# This target creates the ISO used for building the image.
prepare-iso: check-deps $(STAGING_DIR)/$(ISO_NAME)

$(STAGING_DIR)/$(ISO_NAME): $(DOWNLOAD_DIR)/$(ISO_NAME)
	@echo "🔧 Step 2: Preparing Staging Area..."
	@mkdir -p $(STAGING_DIR)
	
	@echo "   -> Copying Kernel and Initrd to staging..."
	@cp $(DOWNLOAD_DIR)/$(KERNEL_NAME) $(STAGING_DIR)/
	@cp $(DOWNLOAD_DIR)/$(INITRD_NAME) $(STAGING_DIR)/
	
	@if [ "$(PATCH_IRONIC)" = "true" ]; then \
		echo "   -> 💉 Injecting Ironic Hook (PATCH_IRONIC=true)..."; \
		sudo bash $(SCRIPT_PATCH) $(DOWNLOAD_DIR)/$(ISO_NAME) $(STAGING_DIR)/$(ISO_NAME); \
	else \
		echo "   -> ⚠️  Using Standard ISO (PATCH_IRONIC=false)..."; \
		cp $(DOWNLOAD_DIR)/$(ISO_NAME) $(STAGING_DIR)/$(ISO_NAME); \
	fi

# 3. Build QCOW2 Image & Patch Device
image: check-deps $(FINAL_IMAGE) $(FINAL_IMAGE).sha512

# 5. Checksum manifest, computed after post-processing (the patch changes the image).
# Verify with: cd $(STAGING_DIR) && sha512sum -c <image>.sha512
$(FINAL_IMAGE).sha512: $(FINAL_IMAGE)
	@echo "🔐 Step 5: Generating SHA512 checksum..."
	@cd $(STAGING_DIR) && sha512sum $(notdir $(FINAL_IMAGE)) > $(notdir $(FINAL_IMAGE)).sha512
	@echo "   -> $(FINAL_IMAGE).sha512"

$(FINAL_IMAGE): $(STAGING_DIR)/$(ISO_NAME)
	@echo "🏗️  Step 3: Building $(FORMAT) Image..."
	sudo bash $(SCRIPT_BUILD) \
		-v $(VERSION) \
		-d $(STAGING_DIR) \
		-f $(FORMAT) \
		-b $(BOOT_MODE) \
		-p $(PRODUCT) \
		-l $(LOG_DIR) \
		-t $(INSTALL_TIMEOUT) \
		$(if $(CPUS),-c $(CPUS)) \
		$(if $(MEMORY),-m $(MEMORY)) \
		$(if $(DISK_SIZE),-s $(DISK_SIZE))
	@echo "🔧 Step 4: Post-processing image..."
	@if [ "$(FORMAT)" = "qcow2" ]; then \
		echo "   -> Removing hardcoded install device from Harvester config..."; \
		sudo bash $(SCRIPT_PATCH_DEVICE) $(FINAL_IMAGE); \
	else \
		echo "   -> ⚠️ Skipping device patch (only supported for qcow2 format)."; \
	fi

# Utilities
clean:
	@echo "🧹 Cleaning up staging and artifacts..."
	rm -rf $(STAGING_DIR)
	rm -rf $(DOWNLOAD_DIR)
	rm -rf harvester-installer.log
	rm -rf $(LOG_DIR)

help:
	@echo "Usage: make [target] [variables]"
	@echo ""
	@echo "Variables:"
	@echo "  PATCH_IRONIC  Inject Ironic hook? true/false (default: false)"
	@echo "  VERSION       Harvester version (default: v1.9.1)"
	@echo "  PRIME         Build SUSE Virtualization (Prime)? true/false (default: false)"
	@echo "                Needs the PRIME_BASE_URL environment variable (see README)"
	@echo "  FORMAT        Output format: qcow2 or raw-zst (default: qcow2)"
	@echo "  CPUS          Installer VM vCPU count (default: 2 cores x 2 threads)"
	@echo "  MEMORY        Installer VM memory in MB (default: 8192, or 4096 if host RAM < 8.5 GB)"
	@echo "  DISK_SIZE     Virtual disk size, e.g. 250G (default: 250G)"
	@echo "  LOG_DIR       Directory for installer logs (default: logs)"
	@echo "  INSTALL_TIMEOUT  Max installation duration in seconds (default: 3600)"
	@echo ""
	@echo "Examples:"
	@echo "  make                          # Build STANDARD Harvester QCOW2"
	@echo "  make PATCH_IRONIC=true        # Build PATCHED Harvester QCOW2"
	@echo "  make PRIME=true               # Build SUSE Virtualization (Prime) QCOW2"
	@echo "  make clean                    # Remove artifacts"
