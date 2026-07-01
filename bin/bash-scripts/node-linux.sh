#!/usr/bin/env bash

# Description:
#       This will apply the required configuration to allow the Linux machine to be 
#       used as a k8s node in Rancher.
#
# Usage:
#       export RKE_VERSION=rke2
#       export CIFS_PLUGIN=true
#       export EC_NONREBOOT=<SERVER-FQDN:caas_patch_grp>

set -eu
echo "LINUX NODE BUILD"

# Global variables
. /etc/os-release
proxy_port=${PROXY_PORT:="912"}
its_node=${ITS_NODE:="false"}
install_cifs_plugin=${CIFS_PLUGIN:="false"}
rke_version=${RKE_VERSION:=""}
caas_group=$(cat /etc/intel/caas_patch_grp)
ec_nonreboot="$(hostname -f):${caas_group}"
docker_ver="26.1.5"
SLES_TAIL="_ce-150000.212.1"
UBUNTU_TAIL="_"
RHEL_TAIL="_"
DOCKVER=$docker_ver$SLES_TAIL

# Set up proxy
proxy="proxy-dmz.intel.com:${proxy_port}/"
docker_proxy='"HTTP_PROXY=http://'${proxy}'" "HTTPS_PROXY=http://'${proxy}'" "NO_PROXY=127.0.0.1,127.0.1.1,localhost,.intel.com"'
export HTTP_PROXY=http://${proxy}/
export HTTPS_PROXY=http://${proxy}/
export NO_PROXY=127.0.0.1,127.0.1.1,localhost,.intel.com
export http_proxy="http://${proxy}" 
export https_proxy="http://${proxy}"
export no_proxy="localhost,127.0.0.0/8,10.0.0.0/8,.intel.com"

# Check if docker is present on the server
function is_docker_installed(){
    which docker > /dev/null 2>&1 && return 0 || return 1
}

function install_jq_sles(){
    if [[ "${install_cifs_plugin}" == true ]]; then
        echo "Installing jq"
        if ! jq --version; then
cat << EOF >>/etc/zypp/repos.d/Cloud_OTC_Tools.repo
[Cloud_OTC_Tools]
name=Tools to use OTC functions (API, network-setup, helpers) (SLE_12_SP5)
type=rpm-md
baseurl=https://download.opensuse.org/repositories/Cloud:/OTC:/Tools/SLE_12_SP5/?ssl_verify=no
gpgcheck=1
gpgkey=https://download.opensuse.org/repositories/Cloud:/OTC:/Tools/SLE_12_SP5/repodata/repomd.xml.key
enabled=1
EOF
            zypper --gpg-auto-import-keys refresh
            zypper install -y jq
            zypper removerepo $(zypper lr | grep -i cloud_otc | awk '{print $1}')
        else
            echo "jq package already installed"
        fi
    fi
}

function install_rhel_packages(){
    echo "Install rhel packages"
    dnf update
    dnf install -y \
        unzip \
        wget \
        nfs-utils \
        yum-utils \
        device-mapper-persistent-data \
        lvm2 \
        yum-plugin-versionlock \
        jq
}

function install_ubuntu_packages(){
    echo "Install ubuntu packages"
    apt update -y
    apt install -y \
        unzip \
        wget \
        nfs-kernel-server \
        jq \
        software-properties-common
}

function install_sles_packages(){
    echo "Install sles packages"
    zypper refresh
    zypper update -y
    zypper install -y \
        unzip \
        wget \
        nfs-kernel-server
    if [ ! "$VERSION" == "12-SP5" ]; then
        zypper install -y jq
    else
        install_jq_sles
    fi
}

function configure_pam() {
    file=$1

    if [ -L $file ]; then
        echo "warning: pam configuration file ${file} is a symbolic link"
        echo "please see: https://www.suse.com/support/kb/doc/?id=000018934"
        
        source_file=$(readlink -f "${file}")
        echo ""
        echo "converting symbolic link: ${file} into a regular file: ${source_file}"
        rm -f "${file}"; cp "${source_file}" "${file}"
    else
        echo "ok: pam configuration file $file is not a symbolic link"
    fi
}

function disable_ipv6(){
    echo "Disable ipv6"
    if ! grep "ipv6.disable=1" /etc/default/grub; then
        for line in "net.ipv6.conf.all.disable_ipv6" "net.ipv6.conf.default.disable_ipv6" "net.ipv6.conf.lo.disable_ipv6" "net.ipv6.conf.all.forwarding"; do
            if grep $line /etc/sysctl.conf; then
                sed -i "s/$line\s=\s[^1]/$line = 1/g" /etc/sysctl.conf
            else
                # append line if it doesn't exist
                echo "add $line = 1"
                echo "" >> /etc/sysctl.conf
                echo "# caas configuration" >> /etc/sysctl.conf
                echo "$line = 1" >> /etc/sysctl.conf
            fi
        done

        # reload options
        if sysctl -p; then
	  echo "sysctl was reloaded"
 	else
  	  echo "WARNING: sysctl has some incorrect entries"
 	fi
        
	# temporary disable ipv6
        echo 1 > /proc/sys/net/ipv6/conf/all/disable_ipv6
    else
        echo "ipv6 has been disabled in /etc/default/grub"
    fi
}

function configure_filesystem(){
    echo "Configure filesystem"
    dirfstab="/etc/fstab"

    # Check if /infrastructure partition exists
    # If exists it will be used for /var/lib which is where containers live
    echo "Convert /infrastructure into /var/lib"
    if ! grep -q /var/lib ${dirfstab} && grep -q infrastructure ${dirfstab}; then
        if [ ! -z "$(ls -A /infrastructure/fscache)" ]; then
            systemctl stop cachefilesd.service
	    rm -rf /infrastructure/fscache
	fi
        if [ ! -z "$(ls -A /infrastructure)" ]; then
            echo "Infrastructure not empty, exiting"
	    exit 1
        fi
        rm -f /var/lib/docker
        rsync -axqP /var/lib/* /infrastructure/
        mv /var/lib /var/lib.bak
        mkdir /var/lib
        sed -i 's/\s\/infrastructure/ \/var\/lib/g' ${dirfstab}
	umount /infrastructure
        mount -a
    else
        echo "/var/lib already exists or /infrastructure does not exist"
    fi
}

function check_filesystem(){
    echo "Check filesystem"
    size=0
    partition=""

    # Check the size of the partition
    echo "Get size of /var/lib"
    partition="/var/lib"
    size=$(df --output=size /var/lib | tail -n +2)
    size=${size:=0}

    # check if size >= 100GB 
    if [ $size -ge 100000000 ]; then
        human_size=`df -h --output=size /var/lib | tail -n +2`
        echo "${partition} partition size is valid: ${human_size}"
    else
        echo "error: ${partition} partition does not have a valid size: ${size}"
        exit 1
    fi
}

function install_certificates(){
    echo "Install Intel certificates"
    if curl -sL https://dev.caas.intel.com -o /dev/null; then
        echo "Intel certificates already installed"
    else
        case $NAME in
        Ubuntu)
            certs_folder='/usr/local/share/ca-certificates'
            cmd='/usr/sbin/update-ca-certificates'
            ;;
        SLES)
            certs_folder='/etc/pki/trust/anchors'
            cmd='/usr/sbin/update-ca-certificates'
            ;;
        Fedora)
            certs_folder='/etc/pki/ca-trust/source/anchors'
            cmd='/bin/update-ca-trust'
            ;;
        "Red Hat Enterprise Linux")
            certs_folder='/etc/pki/ca-trust/source/anchors'
            cmd='/bin/update-ca-trust'
            ;;
        *)
            echo "Error: unsupported OS $NAME"
            exit 1
            ;;
        esac

        for certs_file in "IntelSHA256TrustChain-Base64.zip" "IntelSHA384TrustChain-Base64.zip" "IntelSHA512TrustChain-Base64.zip"; do
            certs_url="http://certificates.intel.com/repository/certificates/TrustBundles/$certs_file"
            wget --no-proxy $certs_url -O $certs_folder/$certs_file
            unzip -u $certs_folder/$certs_file -d $certs_folder
            rm $certs_folder/$certs_file
            chmod 644 $certs_folder/*.crt
        done
        eval "$cmd"
    fi
}

function check_certificates(){
    echo "Test certificates"
    if curl -sL https://dev.caas.intel.com -o /dev/null; then
        echo "Intel certificates are installed"
    else
        echo "Error: certificates not working"
        exit 1
    fi
}

function install_rhel_docker(){
    echo "Install rhel docker"

    if is_docker_installed; then
        echo "Docker is present, it won't be installed"
        return 0
    fi

    # To see available version run: dnf --showduplicate --release=22 list docker-ce
    # This version has been tested in rhel 8.6 with centos repos version 8
    docker_version="19.03.15-3.el8"

    # Add repo
cat >/etc/yum.repos.d/caas-docker-stable.repo <<-EOF
[caas-docker-stable]
name=CaaS Docker stable Repository
baseurl=https://download.docker.com/linux/centos/8/x86_64/stable
enabled=1
gpgcheck=1
gpgkey=https://download.docker.com/linux/centos/gpg
EOF
    yum-config-manager --enable caas-docker-stable

    # Install docker
    dnf update -y
    dnf -y -q install docker-ce-$docker_version docker-ce-cli-$docker_version
    yum versionlock docker-ce-$docker_version
}

function install_ubuntu_docker(){
    echo "Install ubuntu docker"

    if is_docker_installed; then
        echo "Docker is present, it won't be installed"
        return 0
    fi

    # Add repo
    curl -fsSL https://download.docker.com/linux/ubuntu/gpg | apt-key add -
    add-apt-repository -y \
        "deb [arch=amd64] https://download.docker.com/linux/ubuntu \
        $(lsb_release -cs) \
        stable"

    # Install docker
    echo 'Acquire::https::Proxy::download.docker.com  "http://'${proxy}'";' >> /etc/apt/apt.conf
    apt-get -qq update
    apt-get -qq -y install docker-ce docker-ce-cli
    apt-mark hold docker-ce docker-ce-cli
}

function install_sles_docker(){
    echo "Install sles docker"

    if is_docker_installed; then
        echo "Docker is present, it won't be installed"
        return 0
    fi

    # set up docker version
    # this can be set by checking the supported version by rancher and repo available
    # packages:
    # https://www.suse.com/suse-rancher/support-matrix/all-supported-versions/rancher-v2-6-3/
    # zypper search -s docker
    repo_version="15-SP4"
    docker_version=$docker_ver$SLES_TAIL
    #if [[ "${VERSION_ID}" == "15.3" ]]; then
    #    repo_version="15-SP3"
    #    # docker_version="20.10.14_ce-150000.163.1"
    #fi
    
    #if [[ "${VERSION_ID}" == "15.4" ]]; then
    #    repo_version="15-SP4"
        # docker_version="20.10.14_ce-150000.163.1"
    #fi

    # Set up Intel repos
    repo_url='repo-eg01.cps.intel.com/updates.suse.com'
    if cat /etc/zypp/repos.d/* | grep -q 'linuxset.intel.com'; then
        repo_url='linuxset.intel.com/SUSE-Updates'
    elif cat /etc/zypp/repos.d/* | grep -q 'fm1cbrepo01.cps.intel.com'; then
        repo_url='fm1cbrepo01.cps.intel.com/updates.suse.com'
    elif cat /etc/zypp/repos.d/* | grep -q 'eg2cbrepo01.cps.intel.com'; then
        repo_url='eg2cbrepo01.cps.intel.com/updates.suse.com'
    fi
    echo "Repo to be used: ${repo_url}"

    # Add container repos
    zypper removerepo SLE-Module-Containers-Pool
    zypper removerepo SLE-Module-Containers-Updates

    zypper addrepo --type rpm-md --name SLE-Module-Containers-Pool \
    http://${repo_url}/Products/SLE-Module-Containers/${repo_version}/x86_64/product/ \
    Containers_Module_x86_64:SLE-Module-Containers-Pool
    zypper addrepo -f --type rpm-md --name SLE-Module-Containers-Updates \
    http://${repo_url}/Updates/SLE-Module-Containers/${repo_version}/x86_64/update/ \
    Containers_Module_x86_64:SLE-Module-Containers-Updates

    # Install docker
    zypper refresh
    zypper install -f -y docker=$docker_version
    zypper addlock docker
    zypper addlock docker-ce
}

function configure_docker(){
    echo "Configure docker service"

    mkdir -p /etc/systemd/system/docker.service.d
    echo -e "[Service]\nEnvironment=${docker_proxy}" > /etc/systemd/system/docker.service.d/proxy.conf
        
    test -f /root/.docker/config.json && rm -f /root/.docker/config.json || echo "docker config not present"

    systemctl daemon-reload
    systemctl restart docker
    systemctl enable docker
}

function check_docker(){
    echo "Check docker installation"
    # Check if docker is enabled
    docker_enabled=`systemctl list-unit-files | grep docker`
    if [[ "${docker_enabled}" = *"enabled"* ]]; then 
        echo "Docker service enabled" 
    else 
        echo "Error: docker service not enabled"
        exit 1 
    fi

    # Check if docker has the right proxies
    docker_config=`systemctl show --property=Environment docker`
    if echo "${docker_config}" | grep -q PROXY ; then
        echo "Docker proxy configured"
    else
        echo "Error: docker proxy not configured"
        exit 1
    fi
}

function enable_and_start_service(){
    echo "Enable and start service $1"

    systemctl start $1
    systemctl enable $1
}

function run_dnsupdate(){
    if [ -f /etc/cron.d/updatedns ]; then
        echo "Run dnsupdate"
        /opt/quest/sbin/dnsupdate -v -h $(hostname -f) `ip -f inet addr show dev eth0 | sed -n 's/^ *inet *\([.0-9]*\).*/\1/p' | head -1`
    fi
}

function configure_cifs(){
    if [[ "${install_cifs_plugin}" == true ]]; then
        echo "Configure cifs plugin"

        if [ ! -f /var/lib/kubelet/volumeplugins/fstab~cifs/cifs  ]; then
            # Download plugin
            mkdir -p /var/lib/kubelet/volumeplugins/fstab~cifs
            curl -L -O https://raw.githubusercontent.com/fstab/cifs/master/cifs
            chmod 755 cifs
            mv cifs /var/lib/kubelet/volumeplugins/fstab~cifs
        else
            echo "cifs plugin is already present"
        fi

        if ! /var/lib/kubelet/volumeplugins/fstab~cifs/cifs init | grep -i success; then
            echo "Error: cifs plugin init failed"
            exit 1
        fi
    fi
}


function add_sysctl_configs() {
    grep "net.ipv4.ip_forward" /etc/sysctl.conf && \
        sed -i "s/net\.ipv4\.ip_forward.*/net.ipv4.ip_forward = 1/g" /etc/sysctl.conf || \
        echo "net.ipv4.ip_forward = 1" >> /etc/sysctl.conf
    
    grep "vm.overcommit_memory" /etc/sysctl.conf && \
        sed -i "s/vm\.overcommit_memory.*/vm.overcommit_memory = 1/g" /etc/sysctl.conf || \
        echo "vm.overcommit_memory = 1" >> /etc/sysctl.conf

    grep -E "kernel.panic(\s|=)" /etc/sysctl.conf && \
        sed -i "s/kernel\.panic(\s|=).*/kernel.panic = 10/g" /etc/sysctl.conf || \
        echo "kernel.panic = 10" >> /etc/sysctl.conf
    
    grep "kernel.panic_on_oops" /etc/sysctl.conf && \
        sed -i "s/kernel\.panic_on_oops.*/kernel.panic_on_oops = 1/g" /etc/sysctl.conf || \
        echo "kernel.panic_on_oops = 1" >> /etc/sysctl.conf

    sysctl -w kernel.panic_on_oops=1
    sysctl -w kernel.panic=10
    sysctl -w vm.overcommit_memory=1
    sysctl -w net.ipv4.ip_forward=1
}

# TODO:
# test this in ubuntu, auditd is not  installed by default
function configure_its(){
    if [[ "${its_node}" == true ]]; then
        echo "Configure ITS node"

        grep "/usr/bin/dockerd" /etc/audit/rules.d/docker.rules || \
            echo "-w /usr/bin/dockerd -k docker" >> /etc/audit/rules.d/docker.rules
        
        grep "/etc/docker/daemon.json" /etc/audit/rules.d/docker.rules || \
            echo "-w /etc/docker/daemon.json -k docker" >> /etc/audit/rules.d/docker.rules

        augenrules
        service auditd restart

cat > /etc/docker/daemon.json << EOF
{
"log-level": "warn",
"log-driver": "json-file",
"icc" : false,
"userland-proxy" : false,
"log-opts": {
    "max-size": "10m",
    "max-file": "5"
    }
}
EOF
        systemctl restart docker
        if ! groups etcd; then
            groupadd --gid 52034 etcd
            useradd --comment "etcd service account" --uid 52034 --gid 52034 etcd
        fi
    fi
}

function disable_sles_repos(){
    repos=( $(zypper lr -E -e - |grep name= | cut -d'=' -f2) )
    for repo in ${repos[@]}; do
        if ! zypper refresh $repo; then
            zypper mr -d $repo
        fi 
    done
}

#--------------------------------------------------------------------------------
check_host_or_ip() {
    # Regular expression to match IPv4 address pattern
    ipv4_pattern='^([0-9]{1,3}\.){3}[0-9]{1,3}$'

    if [[ $1 =~ $ipv4_pattern ]]; then
        address_type="IP"
    elif host "$1" >/dev/null 2>&1; then
        address_type="FQDN"
    else
        echo "Error no host or ip: $1"
        exit 1
    fi
}
extract_caas_ga() {
        # Split input string by comma
    IFS=',' read -ra entries <<< "$ec_nonreboot"
    # Loop through each entry
    for entry in "${entries[@]}"
    do
        IFS=':' read -ra addr_grp <<< "$entry"
        check_host_or_ip "${addr_grp[0]}"
        if [ "${address_type}" == "IP" ]; then
            if [ "${addr_grp[0]}" == "$(hostname -i)" ]; then
                nonrebootgroup="${addr_grp[1]}"
                break
            fi
        fi
        if [ "${address_type}" == "FQDN" ]; then
            if [ "${addr_grp[0]}" == "$(hostname -f)" ]; then
                nonrebootgroup="${addr_grp[1]}"
                break
            fi
        fi
    done
}

if cat /etc/motd | grep -q "EC Image"; then
    systemtype="EC"
    echo EC Nonreboot: $ec_nonreboot
    if [ "${ec_nonreboot}" != "" ]; then
        extract_caas_ga
         #caas_ga3
        echo ${nonrebootgroup} > /etc/intel/caas_patch_grp
    else
        echo "EC System, so requires non reboot label, i.e. caas_ga3"
	exit 1
    fi
fi

if [ "${rke_version}" == "rke1" ]; then
    # Check if server is already part of a k8s cluster
    if docker ps | grep -q rancher; then
        echo "Error: this server is part of an existing k8s cluster. Clean the server and run this script again"
        exit 1
    fi
else
    if [ "${rke_version}" == "rke2" ]; then
	    echo containerd

            if is_docker_installed; then
                echo "Docker is present, exiting"
                exit 1
            fi

	    if [ -d /etc/rancher/rke2 ]; then
            echo "Error: this server is part of an existing k8s cluster. Clean the server and run this script again"
            exit 1
	    fi
    else
        echo "Wrong RKE version specified"
	    exit 1
    fi
fi

# This will avoid the pam overwrite issue when updating pam,
# that doesn't allow us to ssh into the system anymore.
for pam_file in "common-account" "common-auth" "common-password" "common-session"; do
    configure_pam "/etc/pam.d/${pam_file}"
done

disable_ipv6
case $NAME in
    Ubuntu)
        # Disable needrestart, Ubuntu only
        echo "Disable apt needrestart"
        test -f /etc/apt/apt.conf.d/99needrestart && mv /etc/apt/apt.conf.d/99needrestart{,.disabled} || echo "needrestart not present"

        install_ubuntu_packages
        install_certificates
        check_certificates
        configure_filesystem
        check_filesystem
	add_sysctl_configs
        ;;
    SLES | "SUSE Linux Enterprise High Performance Computing 12 SP5" | "SLE-HPC")
        disable_sles_repos
        install_sles_packages
        install_certificates
        check_certificates
	add_sysctl_configs
        configure_filesystem
        check_filesystem
        ;;
    "Red Hat Enterprise Linux")
        install_rhel_packages
        install_certificates
        check_certificates
        configure_filesystem
        check_filesystem
	add_sysctl_configs
        ;;
    *)
        echo "Error: unsupported OS $NAME"
        exit 1
        ;;
esac

if [ "${rke_version}" == "rke1" ]; then
    case $NAME in
        Ubuntu)
            install_ubuntu_docker 
            ;;
        SLES | "SUSE Linux Enterprise High Performance Computing 12 SP5" | "SLE-HPC")
            install_sles_docker 
            ;;
        "Red Hat Enterprise Linux")
            install_rhel_docker 
            ;;
        *)
            echo "Error: unsupported OS $NAME"
            exit 1
            ;;
    esac
    configure_docker
    check_docker
fi

# PRDs servers resolves to the docker ip when it is installed
# this updates the correct ip of the server
run_dnsupdate

for service in "rpc-statd"; do
    if service --status-all | grep -q $service; then
        enable_and_start_service $service
    else
        echo "$service does not exists"
    fi
done

configure_cifs

configure_its
