#!/bin/bash
# PXE Server Auto Configuration Script for RHEL/AlmaLinux
# Supports multiple versions using ISO mount instead of file copy
# Scriptwriter: lizia102

set -e

# Configuration variables
HTTP_IP="192.168.1.100"
HTTP_ROOT="/var/www/html"
TFTP_ROOT="/var/lib/tftpboot"
ISO_STORAGE="/var/isos"  # Directory to store ISO files
LOG_FILE="/var/log/pxe-setup.log"

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m' # No Color

# Logging function
log() {
    echo -e "$(date '+%Y-%m-%d %H:%M:%S') - $1" | tee -a "$LOG_FILE"
}

# Error handling function
error_exit() {
    log "${RED}ERROR: $1${NC}"
    exit 1
}

# Check if running as root
check_root() {
    if [[ $EUID -ne 0 ]]; then
        error_exit "This script must be run as root"
    fi
}

# Install required packages
install_packages() {
    log "${YELLOW}Installing required packages...${NC}"
    dnf install -y dhcp-server tftp-server httpd syslinux-tftpboot grub2-efi-x64-modules >> "$LOG_FILE" 2>&1 || error_exit "Failed to install packages"
}

# Configure firewall
configure_firewall() {
    log "${YELLOW}Configuring firewall...${NC}"
    firewall-cmd --add-service=dhcp --permanent >> "$LOG_FILE" 2>&1
    firewall-cmd --add-service=tftp --permanent >> "$LOG_FILE" 2>&1
    firewall-cmd --add-service=http --permanent >> "$LOG_FILE" 2>&1
    firewall-cmd --reload >> "$LOG_FILE" 2>&1
}

# Configure DHCP server
configure_dhcp() {
    log "${YELLOW}Configuring DHCP server...${NC}"
    cat > /etc/dhcp/dhcpd.conf << EOF
option architecture-type code 93 = unsigned integer 16;

subnet 192.168.1.0 netmask 255.255.255.0 {
  option routers 192.168.1.1;
  option domain-name-servers 114.114.114.114;
  range 192.168.1.101 192.168.1.200;

  class "pxeclients" {
    match if substring (option vendor-class-identifier, 0, 9) = "PXEClient";
    next-server ${HTTP_IP};

    if option architecture-type = 00:07 {
      filename "alma/efi/BOOT/BOOTX64.EFI";
    } else {
      filename "pxelinux/pxelinux.0";
    }
  }
}
EOF

    systemctl enable --now dhcpd >> "$LOG_FILE" 2>&1 || error_exit "Failed to start DHCP service"
}

# Prepare directory structure
prepare_directories() {
    log "${YELLOW}Creating directory structure...${NC}"
    mkdir -p "${TFTP_ROOT}/pxelinux/pxelinux.cfg"
    mkdir -p "${TFTP_ROOT}/images"
    mkdir -p "${TFTP_ROOT}/alma/efi/BOOT"
    mkdir -p "${ISO_STORAGE}"
    mkdir -p "${HTTP_ROOT}/iso-mounts"
    
    # Create ISO storage directory if it doesn't exist
    mkdir -p "${ISO_STORAGE}"
}

# Copy BIOS boot files
copy_bios_boot_files() {
    log "${YELLOW}Copying BIOS boot files...${NC}"
    cp /usr/share/syslinux/pxelinux.0 "${TFTP_ROOT}/pxelinux/" >> "$LOG_FILE" 2>&1
    cp /usr/share/syslinux/vesamenu.c32 "${TFTP_ROOT}/pxelinux/" >> "$LOG_FILE" 2>&1
    cp /usr/share/syslinux/ldlinux.c32 "${TFTP_ROOT}/pxelinux/" >> "$LOG_FILE" 2>&1
    cp /usr/share/syslinux/libutil.c32 "${TFTP_ROOT}/pxelinux/" >> "$LOG_FILE" 2>&1
}

# Function to add a new OS version
add_os_version() {
    local iso_path="$1"
    local version="$2"
    
    if [[ ! -f "$iso_path" ]]; then
        error_exit "ISO file not found: $iso_path"
    fi

    log "${YELLOW}Adding OS version: $version${NC}"

    # Copy ISO to storage directory
    local iso_dest="${ISO_STORAGE}/${version}.iso"
    if [[ ! -f "$iso_dest" ]]; then
        log "Copying ISO to storage directory..."
        cp "$iso_path" "$iso_dest" >> "$LOG_FILE" 2>&1 || error_exit "Failed to copy ISO file"
    fi

    # Create mount point
    local mount_point="${HTTP_ROOT}/iso-mounts/${version}"
    mkdir -p "$mount_point"

    # Mount ISO to HTTP directory
    log "Mounting ISO to HTTP directory..."
    umount "$mount_point" 2>/dev/null || true
    mount -o loop,ro -t iso9660 "$iso_dest" "$mount_point" >> "$LOG_FILE" 2>&1 || error_exit "Failed to mount ISO"

    # Create version directories for TFTP
    local tftp_version_dir="${TFTP_ROOT}/images/${version}"
    mkdir -p "$tftp_version_dir"

    # Copy boot files for TFTP
    log "Copying boot files for ${version}..."
    cp "${mount_point}/images/pxeboot/vmlinuz" "$tftp_version_dir/" >> "$LOG_FILE" 2>&1
    cp "${mount_point}/images/pxeboot/initrd.img" "$tftp_version_dir/" >> "$LOG_FILE" 2>&1

    # Update BIOS PXE menu
    update_bios_menu

    # Update UEFI boot menu
    update_uefi_menu

    # Add to fstab for automatic mounting on boot
    if ! grep -q "$iso_dest" /etc/fstab; then
        echo "$iso_dest $mount_point iso9660 loop,ro,auto 0 0" >> /etc/fstab
    fi

    log "${GREEN}Successfully added ${version}${NC}"
    log "${YELLOW}Installation source: http://${HTTP_IP}/iso-mounts/${version}${NC}"
}

# Update BIOS PXE menu
update_bios_menu() {
    cat > "${TFTP_ROOT}/pxelinux/pxelinux.cfg/default" << EOF
default vesamenu.c32
prompt 1
timeout 600

menu title PXE Boot Menu
menu tabmsg Press Tab to edit options

$(generate_bios_menu_entries)

menu separator
label local
  menu label Boot from ^local drive
  localboot 0xffff
EOF
}

# Generate BIOS menu entries
generate_bios_menu_entries() {
    local entries=""
    
    for version_dir in "${TFTP_ROOT}/images"/*; do
        if [[ -d "$version_dir" ]]; then
            local version=$(basename "$version_dir")
            local mount_point="${HTTP_ROOT}/iso-mounts/${version}"
            
            if [[ -d "$mount_point" ]]; then
                entries+="label install-${version}\n"
                entries+="  menu label ^Install ${version}\n"
                entries+="  kernel images/${version}/vmlinuz\n"
                entries+="  append initrd=images/${version}/initrd.img ip=dhcp inst.repo=http://${HTTP_IP}/iso-mounts/${version} quiet\n"
                entries+="\n"
            fi
        fi
    done
    
    echo -e "$entries"
}

# Update UEFI boot menu
update_uefi_menu() {
    # Find the first available ISO to copy UEFI bootloader
    for version_dir in "${TFTP_ROOT}/images"/*; do
        if [[ -d "$version_dir" ]]; then
            local version=$(basename "$version_dir")
            local mount_point="${HTTP_ROOT}/iso-mounts/${version}"
            
            if [[ -d "$mount_point" ]]; then
                # Copy UEFI bootloader if not exists
                if [[ ! -f "${TFTP_ROOT}/alma/efi/BOOT/BOOTX64.EFI" ]]; then
                    cp -r "${mount_point}/EFI/BOOT/"* "${TFTP_ROOT}/alma/efi/BOOT/" >> "$LOG_FILE" 2>&1
                fi
                break
            fi
        fi
    done

    # Create UEFI grub.cfg
    cat > "${TFTP_ROOT}/alma/efi/BOOT/grub.cfg" << EOF
set timeout=60

$(generate_uefi_menu_entries)

menuentry 'Reboot' {
    reboot
}
menuentry 'Shutdown' {
    halt
}
EOF
}

# Generate UEFI menu entries
generate_uefi_menu_entries() {
    local entries=""
    local count=1
    
    for version_dir in "${TFTP_ROOT}/images"/*; do
        if [[ -d "$version_dir" ]]; then
            local version=$(basename "$version_dir")
            local mount_point="${HTTP_ROOT}/iso-mounts/${version}"
            
            if [[ -d "$mount_point" ]]; then
                entries+="menuentry 'Install ${version}' --hotkey=${count} {\n"
                entries+="  linuxefi /images/${version}/vmlinuz ip=dhcp inst.repo=http://${HTTP_IP}/iso-mounts/${version} quiet\n"
                entries+="  initrdefi /images/${version}/initrd.img\n"
                entries+="}\n"
                ((count++))
            fi
        fi
    done
    
    echo -e "$entries"
}

# Mount all ISO files from fstab
mount_all_isos() {
    log "${YELLOW}Mounting all ISO files...${NC}"
    for mount_point in "${HTTP_ROOT}/iso-mounts"/*; do
        if [[ -d "$mount_point" ]]; then
            mountpoint -q "$mount_point" || mount "$mount_point" >> "$LOG_FILE" 2>&1
        fi
    done
}

# Start services
start_services() {
    log "${YELLOW}Starting services...${NC}"
    systemctl enable --now httpd >> "$LOG_FILE" 2>&1 || error_exit "Failed to start HTTP service"
    systemctl enable --now tftp.socket >> "$LOG_FILE" 2>&1 || error_exit "Failed to start TFTP service"
    systemctl enable --now dhcpd >> "$LOG_FILE" 2>&1 || error_exit "Failed to start DHCP service"
    
    # Mount all ISOs
    mount_all_isos
}

# Main function
main() {
    check_root
    log "${GREEN}Starting PXE server configuration...${NC}"
    
    install_packages
    configure_firewall
    prepare_directories
    copy_bios_boot_files
    configure_dhcp
    
    # Example: Add initial OS versions
    # Uncomment and modify the following lines to add your OS versions
    # add_os_version "/path/to/AlmaLinux-9.4-x86_64-dvd.iso" "alma9"
    # add_os_version "/path/to/AlmaLinux-10.0-x86_64-dvd.iso" "alma10"
    # add_os_version "/path/to/RHEL-9.4-x86_64-dvd.iso" "rhel9"
    
    start_services
    
    log "${GREEN}PXE server configuration completed successfully!${NC}"
    log "${YELLOW}To add new OS versions, run:${NC}"
    log "${YELLOW}  ./pxe-setup.sh add-version /path/to/iso.iso version_name${NC}"
}

# Function to add a new version (standalone)
add_version() {
    check_root
    if [[ $# -ne 2 ]]; then
        echo "Usage: $0 add-version /path/to/iso.iso version_name"
        exit 1
    fi
    
    local iso_path="$1"
    local version_name="$2"
    
    add_os_version "$iso_path" "$version_name"
    start_services
    
    log "${GREEN}Successfully added version: ${version_name}${NC}"
}

# Function to list available versions
list_versions() {
    echo -e "${YELLOW}Available PXE boot versions:${NC}"
    for version_dir in "${TFTP_ROOT}/images"/*; do
        if [[ -d "$version_dir" ]]; then
            local version=$(basename "$version_dir")
            local mount_point="${HTTP_ROOT}/iso-mounts/${version}"
            local status="${GREEN}(mounted)${NC}"
            
            if ! mountpoint -q "$mount_point"; then
                status="${RED}(not mounted)${NC}"
            fi
            
            echo -e "  ${GREEN}${version}${NC} ${status}"
            echo -e "    HTTP Path: http://${HTTP_IP}/iso-mounts/${version}"
        fi
    done
}

# Function to remove a version
remove_version() {
    if [[ $# -ne 1 ]]; then
        echo "Usage: $0 remove-version version_name"
        exit 1
    fi
    
    local version="$1"
    local tftp_dir="${TFTP_ROOT}/images/${version}"
    local mount_point="${HTTP_ROOT}/iso-mounts/${version}"
    local iso_file="${ISO_STORAGE}/${version}.iso"
    
    if [[ ! -d "$tftp_dir" ]]; then
        error_exit "Version ${version} not found"
    fi
    
    # Unmount and remove
    umount "$mount_point" 2>/dev/null || true
    rm -rf "$tftp_dir"
    rm -rf "$mount_point"
    rm -f "$iso_file"
    
    # Remove from fstab
    sed -i "\|${iso_file}|d" /etc/fstab
    
    # Update menus
    update_bios_menu
    update_uefi_menu
    
    log "${GREEN}Successfully removed version: ${version}${NC}"
}

# Function to remount all ISOs
remount_isos() {
    log "${YELLOW}Remounting all ISO files...${NC}"
    for mount_point in "${HTTP_ROOT}/iso-mounts"/*; do
        if [[ -d "$mount_point" ]]; then
            umount "$mount_point" 2>/dev/null || true
            mount "$mount_point" >> "$LOG_FILE" 2>&1
        fi
    done
    log "${GREEN}All ISOs remounted successfully${NC}"
}

# Handle command line arguments
case "${1:-}" in
    "add-version")
        shift
        add_version "$@"
        ;;
    "list-versions")
        list_versions
        ;;
    "remove-version")
        shift
        remove_version "$@"
        ;;
    "remount")
        remount_isos
        ;;
    "")
        main
        ;;
    *)
        echo "Usage: $0 [add-version|list-versions|remove-version|remount]"
        echo "  add-version /path/to/iso.iso version_name"
        echo "  list-versions"
        echo "  remove-version version_name"
        echo "  remount"
        exit 1
        ;;
esac
