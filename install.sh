#!/bin/bash

#Configuration options
RPI_IMG=2025-12-04-raspios-trixie-arm64-lite.img
NFS_EXPORT=/nfs-exports/raspios
SD_CARD=/dev/sdb
MNT=/mnt

bold=$(tput bold)
normal=$(tput sgr0)

NFS_SERVER_IP_CIDR=$(ip -o -4 addr show scope global | awk '{print $4}')
NFS_SERVER_IP=$(echo ${NFS_SERVER_IP_CIDR} | cut -d/ -f1)
ESCAPED_NFSROOT=$(printf '%s\n' "${NFS_SERVER_IP}:${NFS_EXPORT}" | sed 's/[&]/\\&/g')
NFS_SERVER_SUBNET=$(echo ${NFS_SERVER_IP_CIDR} | head -n1 | \
while IFS=/ read ip cidr; do
  IFS=. read -r a b c d <<< "$ip"
  mask=$(( 0xFFFFFFFF << (32-cidr) & 0xFFFFFFFF ))
  net=$(( (a<<24 | b<<16 | c<<8 | d) & mask ))
  printf "%d.%d.%d.%d/%s\n" \
    $((net>>24&255)) $((net>>16&255)) $((net>>8&255)) $((net&255)) "$cidr"
done)
NFS_EXPORT_ENTRY="${NFS_EXPORT}     ${NFS_SERVER_SUBNET}(rw,no_root_squash,async,insecure)"

echo "This will copy the image to ${bold}${NFS_EXPORT}${normal}"
echo "and write the boot partition to drive ${bold}${SD_CARD}${normal}"
echo "The NFS server IP is ${bold}${NFS_SERVER_IP}${normal} and accepts connections from ${bold}${NFS_SERVER_SUBNET}${normal}"

while true
do
    read -r -p 'Do you want to continue? [y/n]' choice
    case "$choice" in
      n|N) exit 0;;
      y|Y) break;;
      *) exit 1;;
    esac
done


if [ ! -f ${RPI_IMG}.xz ] && [ ! -f ${RPI_IMG} ]; then
    echo "Downloading ${RPI_IMG}.xz"
    curl -L -O https://downloads.raspberrypi.com/raspios_lite_arm64/images/raspios_lite_arm64-2025-12-04/${RPI_IMG}.xz
fi

if [ -f ${RPI_IMG}.xz ]; then
    echo "Computing ${RPI_IMG}.xz checksum..."
    SHA=$(sha256sum ./${RPI_IMG}.xz | awk '{print $1}')

    if [ "${SHA}" != "681a775e20b53a9e4c7341d748a5a8cdc822039d8c67c1fd6ca35927abbe6290" ]; then
        echo "Invalid SHA256 for ${RPI_IMG}.xz: ${SHA}"
        exit 1
    fi
fi

if [ ! -f ${RPI_IMG} ]; then
    echo "Extracting..."
    unxz ${RPI_IMG}.xz
    RET=$?
    if [ $RET -ne 0 ]; then
        echo "Failed to extract ${RPI_IMG}.xz - ${RET}"
        exit 1
    fi
fi

# Extract sector size (logical)
sector_size=$(sudo fdisk -l ${RPI_IMG} | grep "Sector size (logical/physical)" | sed -E 's/.*Sector size \(logical\/physical\): *([0-9]+) *bytes.*/\1/')
# Extract partition offsets
boot_partition_end=$(sudo fdisk -l ${RPI_IMG} | awk '/img1/ {print $3}')
root_partition_start=$(sudo fdisk -l ${RPI_IMG} | awk '/img2/ {print $2}')
root_byte_offset=$(($root_partition_start * $sector_size))

echo "Sector Size: ${bold}$sector_size bytes${normal}"
echo "Boot Partition End: ${bold}$boot_partition_end${normal}"
echo "Root Partition Offset (start sector): ${bold}$root_partition_start${normal}"
echo "Root Byte Offset: ${bold}$root_byte_offset${normal} bytes"

#https://raspberrypi.stackexchange.com/questions/628/how-do-i-configure-the-raspberry-pi-to-boot-with-an-nfs-root

echo "Installing NFS server"
#Install the NFS server package
sudo apt update && sudo apt install -y nfs-kernel-server

echo "Copying root partition to ${NFS_EXPORT}"
#Copy root partition to NFS share
sudo mkdir -p ${NFS_EXPORT}
sudo mount -o loop,offset=${root_byte_offset} ${RPI_IMG} ${MNT}
RET=$?
if [ $RET -ne 0 ]; then
    echo "Failed to mount ${RPI_IMG} (offset ${root_byte_offset}) on ${MNT}"
    exit 1
fi
sudo cp -rav ${MNT}/* ${NFS_EXPORT}
sudo sed -i \
  -e 's/^MODULES=.*/MODULES=netboot/' \
  ${NFS_EXPORT}/etc/initramfs-tools/initramfs.conf
sudo umount ${MNT}

#Set fstab to mount NFS rootfs
sudo sed -i \
  "s#^PARTUUID=[^ ]*[[:space:]]\+/[[:space:]]\+ext4[[:space:]].*#${ESCAPED_NFSROOT} / nfs defaults 0 0#" \
  ${NFS_EXPORT}/etc/fstab

echo "Writing boot drive ${SD_CARD}"
#Write SD Card boot partition
sudo dd if=${RPI_IMG} of=${SD_CARD} bs=${sector_size} count=${boot_partition_end} status=progress
sudo sync

echo "Delete the second partition on the sd card"
#Delete second partition on SD
# to delete the partition programatically (rather than manually)
# we're going to simulate the manual input to fdisk
# The sed script strips off all the comments
sed -e 's/\s*\([\+0-9a-zA-Z]*\).*/\1/' << EOF | sudo fdisk ${SD_CARD}
  d # delete partition
  2 # partion number 2
  p # print the in-memory partition table
  w # write the partition table
  q # and we're done
EOF
sudo sync

echo "Modifying cmdline.txt for nfs rootfs"
#Modify cmdline.txt to do nfs rootfs
sudo mount ${SD_CARD}1 ${MNT}
RET=$?
if [ $RET -ne 0 ]; then
    echo "Failed to mount ${SD_CARD}1 on ${MNT}"
    exit 1
fi
sudo sed -i \
  -e 's#root=PARTUUID=[^ ]*#root=/dev/nfs#' \
  -e 's#rootfstype=ext4#rootfstype=nfs#' \
  -e "/nfsroot=[^ ]*/! s#\$# nfsroot=${ESCAPED_NFSROOT}#" \
  -e '/\<ip=dhcp\>/! s#$# ip=dhcp#' \
  ${MNT}/cmdline.txt
sudo umount ${MNT}

echo "Adding share to NFS exports"
#Add line to /etc/exports to export the share
grep -qxF "${NFS_EXPORT_ENTRY}" /etc/exports || echo "${NFS_EXPORT_ENTRY}" | sudo tee -a /etc/exports > /dev/null
sudo exportfs -rv

echo "Complete!"
