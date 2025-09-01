一个 **PXE 服务器的自动化配置脚本**，主要设计用于 **RHEL (Red Hat Enterprise Linux) 或 AlmaLinux** 系列的发行版。

**脚本的核心功能和设计思路：**

1. **PXE (Preboot Execution Environment)**：允许计算机通过网络引导，而不是从本地硬盘驱动器启动。这对于自动化操作系统安装非常有用。
2. **多版本支持（ISO 挂载）**：脚本的亮点在于它 **不直接复制 ISO 中的文件**，而是将 ISO 文件存储在一个中央位置 (`/var/isos`)，并在 HTTP 服务器的目录下 **挂载** 这些 ISO 文件。这样做的优点是：
   * **节省空间**：避免了在 TFTP 目录中复制大量文件。
   * **易于管理**：添加或删除新操作系统版本只需要处理 ISO 文件和挂载点。
   * **更接近真实安装源**：模拟了从网络仓库安装。
3. **自动化配置**：脚本会执行以下操作：
   * **安装必需的软件包**：`dhcp-server`, `tftp-server`, `httpd`, `syslinux-tftpboot`, `grub2-efi-x64-modules`。
   * **配置防火墙**：开放 DHCP, TFTP, HTTP 服务端口。
   * **配置 DHCP 服务器** (`dhcpd.conf`)：
     * 设置 PXE 客户端的 `next-server`（TFTP/HTTP 服务器 IP）。
     * 根据客户端的架构（UEFI/BIOS）指定不同的引导文件名 (`filename`)。
     * 为 UEFI (`00:07`) 指定 `alma/efi/BOOT/BOOTX64.EFI`。
     * 为 BIOS 指定 `pxelinux/pxelinux.0`。
   * **准备目录结构**：创建 TFTP 根目录 (`/var/lib/tftpboot`)、ISO 存储目录 (`/var/isos`) 和 HTTP 挂载目录 (`/var/www/html/iso-mounts`)。
   * **复制 BIOS 引导文件**：将 `pxelinux.0`, `vesamenu.c32`, `ldlinux.c32`, `libutil.c32` 等 Syslinux 文件复制到 TFTP 目录。
   * **添加操作系统版本** (`add_os_version` 函数)：
     * 接收 ISO 文件路径和版本名称。
     * 将 ISO 复制到 `/var/isos`。
     * 在 `/var/www/html/iso-mounts/` 下创建挂载点。
     * 将 ISO **挂载** 到该挂载点。
     * 从挂载点复制 `vmlinuz` 和 `initrd.img` 到 TFTP 的 `/images/<version>/` 目录。
     * 更新 PXE 引导菜单（BIOS 的 `pxelinux.cfg/default` 和 UEFI 的 `grub.cfg`）。
     * 将 ISO 挂载信息添加到 `/etc/fstab`，实现开机自动挂载。
   * **更新引导菜单**：
     * **BIOS (Syslinux)**：创建 `pxelinux.cfg/default` 文件，使用 `vesamenu.c32` 提供菜单，包含每个已添加版本的安装选项，使用 `ip=dhcp` 和 `inst.repo=http://<HTTP_IP>/iso-mounts/<version>` 参数。
     * **UEFI (GRUB)**：创建 `alma/efi/BOOT/grub.cfg` 文件，包含每个已添加版本的安装选项，使用 `linuxefi` 和 `initrdefi` 命令，同样指定 `inst.repo` 参数。
   * **启动和启用服务**：`dhcpd`, `httpd`, `tftp.socket`。
   * **提供命令行接口**：
     * `./pxe-mount-provision.sh`：执行主设置流程。
     * `./pxe-mount-provision.sh add-version /path/to/iso.iso version_name`：添加一个新的操作系统版本。
     * `./pxe-mount-provision.sh list-versions`：列出当前已添加的 PXE 引导版本及其状态。
