# RPI-NFS
This script will create an NFS share on a local machine to be the rootfs for a raspberry pi.

It will configure the copied rootfs and SD Card to be able boot an NFS rootfs served by the machine this script is run on.

It does not extract the rootfs to the SD Card so a **1Gb SD Card** is sufficient.

It does not configure any overclocking.

A keyboard, mouse & monitor connected to the PI will be required to complete the OS installation.

## Variables
Variables defined in the script are as follows.

**RPI_IMG** The downloaded image name, generally leave this alone

**NFS_EXPORT** Where the rootfs will be copied to, and shared over NFS (/nfs-exports/raspios)

**SD_CARD** The SD Card device (/dev/sdb) for booting the RPI

**MNT** The temporary mount point (/mnt)

and then run ./install.sh
