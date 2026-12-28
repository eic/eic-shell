#!/bin/bash

## Simple setup script that installs the container
## in your local environment under $PREFIX/local/lib
## and creates a simple top-level launcher script
## that launches the container for this working directory
## with the $EIC_SHELL_PREFIX variable pointing
## to the $PREFIX/local directory

ORGANIZATION="eicweb"
CONTAINER="eic_xl"
VERSION="nightly"
PREFIX="$PWD"
FORCE_DOCKER=false

function print_the_help {
  echo "USAGE:  ./install.sh [-p PREFIX] [-v VERSION]"
  echo "OPTIONAL ARGUMENTS:"
  echo "          -p,--prefix        Working directory to deploy the environment (D: $PREFIX)"
  echo "          -t,--tmpdir        Change tmp directory (D: $([[ -z "$TMPDIR" ]] && echo "/tmp" || echo "$TMPDIR"))"
  echo "          -n,--no-cvmfs      Disable check for local CVMFS (D: enabled)"
  echo "          -o,--organization  Organization (D: $ORGANIZATION) (requires cvmfs)"
  echo "          -c,--container     Container family (D: $CONTAINER)"
  echo "          -v,--version       Version to install (D: $VERSION)"
  echo "          -d,--docker        Force docker installation"
  echo "          -h,--help          Print this message"
  echo ""
  echo "  Set up containerized development environment."
  echo ""
  echo "EXAMPLE: ./install.sh" 
  exit
}

while [ $# -gt 0 ]; do
  key=$1
  case $key in
    -p|--prefix)
      PREFIX=$(realpath ${2?Missing argument. Use --help for more info.})
      shift
      shift
      ;;
    -t|--tmpdir)
      export TMPDIR=${2?Missing argument. Use --help for more info.}
      export APPTAINER_TMPDIR=${2?Missing argument. Use --help for more info.}
      export SINGULARITY_TMPDIR=${2?Missing argument. Use --help for more info.}
      shift
      shift
      ;;
    -n|--no-cvmfs)
      DISABLE_CVMFS_USAGE=true
      shift
      ;;
    -o|--organization)
      ORGANIZATION=${2?Missing argument. Use --help for more info.}
      shift
      shift
      ;;
    -c|--container)
      CONTAINER=${2?Missing argument. Use --help for more info.}
      shift
      shift
      ;;
    -v|--version)
      VERSION=${2?Missing argument. Use --help for more info.}
      shift
      shift
      ;;
    -d|--docker)
      FORCE_DOCKER=true
      shift
      ;;
    -h|--help)
      print_the_help
      exit 0
      ;;
    *)
      echo "ERROR: unknown argument: $key"
      echo "use --help for more info"
      exit 1
      ;;
  esac
done

## create prefix if needed
mkdir -p $PREFIX || exit 1
pushd $PREFIX

if [ ! -d $PREFIX ]; then
  echo "ERROR: not a valid directory: $PREFIX"
  echo "use --help for more info"
  exit 1
fi

echo "Setting up development environment for eicweb/$CONTAINER:$VERSION"

mkdir -p $PREFIX/local/lib || exit 1

function install_singularity() {
  SINGULARITY=
  ## check for an apptainer install
  ## default to apptainer if found
  if [ $(type -P apptainer ) ]; then
    SINGULARITY=$(which apptainer)
    SINGULARITY_VERSION=`$SINGULARITY --version`
  fi
  if [ -z "$SINGULARITY" ]; then
    ## check for a singularity install
    ## default to singularity if new enough
    if [ $(type -P singularity ) ]; then
      SINGULARITY=$(which singularity)
      SINGULARITY_VERSION=$($SINGULARITY --version)
      if [ ${SINGULARITY_VERSION:0:1} = 2 ]; then
        ## too old, look for something else
        SINGULARITY=
      fi
    fi
  fi
  if [ -z "$SINGULARITY" ]; then
    ## first priority: a known good install (this one is on JLAB)
    if [ -d "/apps/singularity/3.7.1/bin/" ]; then
      SINGULARITY="/apps/singularity/3.7.1/bin/singularity"
    ## whatever is in the path is next
    elif [ $(type -P singularity ) ]; then
      SINGULARITY=$(which singularity)
    ## cvmfs apptainer is last resort (sandbox mode can cause issues)
    elif [ -f "/cvmfs/oasis.opensciencegrid.org/mis/apptainer/bin/apptainer" ]; then
      SINGULARITY="/cvmfs/oasis.opensciencegrid.org/mis/apptainer/bin/apptainer"
    ## cvmfs singularity is last resort (sandbox mode can cause issues)
    elif [ -f "/cvmfs/oasis.opensciencegrid.org/mis/singularity/bin/singularity" ]; then
      SINGULARITY="/cvmfs/oasis.opensciencegrid.org/mis/singularity/bin/singularity"
    ## not good...
    else
      echo "ERROR: no apptainer or singularity found, please make sure you have apptainer or singularity in your \$PATH"
      exit 1
    fi
  fi
  echo " - Found apptainer/singularity at $SINGULARITY"

  ## get singularity version
  ## we only care if is 2.x or not, so we can use singularity --version 
  ## which returns 2.xxxxx for version 2
  SINGULARITY_VERSION=`$SINGULARITY --version`
  SIF=
  if [ ${SINGULARITY_VERSION:0:1} = 2 ]; then
    SIF="$PREFIX/local/lib/${CONTAINER}-${VERSION}.simg"

    echo "WARNING: your singularity version $SINGULARITY_VERSION is ancient, we strongly recommend using version 3.x"
    echo "We will attempt to use a fall-back SIMG image to be used with this singularity version"
    if [ -f /gpfs02/eic/athena/${CONTAINER}-${VERSION}.simg ]; then
      ln -sf /gpfs02/eic/athena/${CONTAINER}-${VERSION}.simg ${SIF}
    else
      echo "Attempting last-resort singularity pull for old image"
      echo "This may take a few minutes..."
      INSIF=`basename ${SIF}`
      singularity pull --name "${INSIF}" docker://eicweb/$CONTAINER:$VERSION
      mv ${INSIF} $SIF
      chmod +x ${SIF}
      unset INSIF
    fi
  ## we are in sane territory, yay!
  else
    ## check if we can just use cvmfs for the image
    SIF="$PREFIX/local/lib/${CONTAINER}-${VERSION}.sif"
    if [ -z "$DISABLE_CVMFS_USAGE" -a -d /cvmfs/singularity.opensciencegrid.org/${ORGANIZATION}/${CONTAINER}:${VERSION} ]; then
      SIF="$PREFIX/local/lib/${CONTAINER}-${VERSION}"
      ## need to cleanup in this case, else it will try to make a subdirectory
      rm -rf ${SIF}
      ln -sf /cvmfs/singularity.opensciencegrid.org/${ORGANIZATION}/${CONTAINER}:${VERSION} ${SIF}
    elif [ -f /cvmfs/eic.opensciencegrid.org/singularity/athena/${CONTAINER}_v${VERSION}.sif ]; then
      ln -sf /cvmfs/eic.opensciencegrid.org/singularity/athena/${CONTAINER}_v${VERSION}.sif ${SIF}
    elif [ -f /gpfs02/cvmfst0/eic.opensciencegrid.org/singularity/athena/${CONTAINER}_v${VERSION}.sif ]; then
      ln -sf /gpfs02/cvmfst0/eic.opensciencegrid.org/singularity/athena/${CONTAINER}_v${VERSION}.sif ${SIF}
    ## check if we have an internal CI image we will use for testing purposes
    elif [ -f $PWD/.gitlab-ci/${CONTAINER}-${VERSION}.sif ]; then
      ln -sf $PWD/.gitlab-ci/${CONTAINER}-${VERSION}.sif ${SIF}
    ## if not, download the container to the system
    else
      ## get the python installer and run the old-style install
      ## work in temp directory
      tmp_dir=$(mktemp -d -t ci-XXXXXXXXXX)
      pushd $tmp_dir
      wget https://eic.github.io/eic-shell/install.py
      chmod +x install.py
      ./install.py -f -c $CONTAINER -v $VERSION .
      INSIF=lib/`basename ${SIF}`
      mv $INSIF $SIF
      chmod +x ${SIF}
      ## cleanup
      popd
      rm -rf $tmp_dir
      unset INSIF
    fi
  fi

  echo $SIF
  ls $SIF 2>&1 > /dev/null && GOOD_SIF=1 
  if [ -z "$SIF" -o -z "$GOOD_SIF" ]; then
    echo "ERROR: no singularity image found"
    exit 1
  else
    echo " - Deployed ${CONTAINER} image: $SIF"
  fi

  ## We want to make sure the root directory of the install directory
  ## is always bound. We also check for the existence of a few standard
  ## locations (/scratch /volatile /cache) and bind those too if found
  echo " - Determining additional bind paths"
  BINDPATH=$(echo ${SINGULARITY_BINDPATH},${APPTAINER_BINDPATH} | tr ',' '\n' | sort -u | tr '\n' ',' | sed 's/^,//;s/,$//')
  echo "   --> system bindpath: $BINDPATH"
  PREFIX_ROOT="/$(realpath $PREFIX | cut -d "/" -f2)"
  for dir in /w /work /media /scratch /volatile /cache /cvmfs /gpfs /gpfs01 /gpfs02 $PREFIX_ROOT; do
    ## only add directories once (match full path entries in comma-separated BINDPATH)
    if [[ ",$BINDPATH," == *,"$dir",* ]]; then
      continue
    fi
    if [ -d $dir ]; then
      echo "   --> $dir"
      BINDPATH=${dir}${BINDPATH:+,$BINDPATH}
    fi
  done

  ## create a new top-level eic-shell launcher script
  ## that sets the EIC_SHELL_PREFIX and then starts apptainer/singularity
cat << EOF > eic-shell
#!/bin/bash

## capture environment setup for upgrades
ORGANIZATION=$ORGANIZATION
CONTAINER=$CONTAINER
TMPDIR=$TMPDIR
VERSION=$VERSION
PREFIX=$PREFIX
DISABLE_CVMFS_USAGE=${DISABLE_CVMFS_USAGE}

function print_the_help {
  echo "USAGE:  ./eic-shell [OPTIONS] [ -- COMMAND ]"
  echo "OPTIONAL ARGUMENTS:"
  echo "          -u,--upgrade       Upgrade the container to the latest version"
  echo "          -n,--no-cvmfs      Disable check for local CVMFS when updating. (D: enabled)"
  echo "          -o,--organization  Organization (D: \$ORGANIZATION) (requires cvmfs)"
  echo "          -c,--container     Container family (D: \$CONTAINER) (requires cvmfs)"
  echo "          -v,--version       Version to install (D: \$VERSION) (requires cvmfs)"
  echo "          -h,--help          Print this message"
  echo ""
  echo "  Start the eic-shell containerized software environment (Apptainer/Singularity version)."
  echo ""
  echo "ENVIRONMENT VARIABLES:"
  echo "          SINGULARITY        Path to the singularity executable (D: detected during installation)"
  echo "          SINGULARITY_OPTIONS  Additional options to pass to singularity exec (D: none)"
  echo "          SINGULARITY_BINDPATH Additional bind paths, comma-separated src[:dest[:opts]] (D: none)"
  echo ""
  echo "EXAMPLES: "
  echo "  - Start an interactive shell: ./eic-shell" 
  echo "  - Upgrade the container:      ./eic-shell --upgrade"
  echo "  - Use different version:      ./eic-shell --version \$(date +%y.%m).0-stable"
  echo "  - Execute a single command:   ./eic-shell -- <COMMAND>"
  echo "  - Use custom singularity:     SINGULARITY=/path/to/singularity ./eic-shell"
  echo "  - Pass singularity options:   SINGULARITY_OPTIONS='--nv' ./eic-shell"
  echo "  - Bind an extra directory:    SINGULARITY_BINDPATH=/data:/mnt ./eic-shell"
  echo ""
  exit
}

UPGRADE=

while [ \$# -gt 0 ]; do
  key=\$1
  case \$key in
    -u|--upgrade)
      UPGRADE=1
      shift
      ;;
    -n|--no-cvmfs)
      DISABLE_CVMFS_USAGE=true
      shift
      ;;
    -c|--container)
      CONTAINER=\${2?Missing argument. Use --help for more info.}
      export SIF=/cvmfs/singularity.opensciencegrid.org/\${ORGANIZATION}/\${CONTAINER}:\${VERSION}
      shift
      shift
      ;;
    -v|--version)
      VERSION=\${2?Missing argument. Use --help for more info.}
      export SIF=/cvmfs/singularity.opensciencegrid.org/\${ORGANIZATION}/\${CONTAINER}:\${VERSION}
      shift
      shift
      ;;
    -h|--help)
      print_the_help
      exit 0
      ;;
    --)
      shift
      break
      ;;
    *)
      echo "ERROR: unknown argument: \$key"
      echo "use --help for more info"
      exit 1
      ;;
  esac
done

if [ ! -z \${UPGRADE} ]; then
  echo "Upgrading eic-shell..."
  if [ -z "\$DISABLE_CVMFS_USAGE" -a -d /cvmfs/singularity.opensciencegrid.org/\${ORGANIZATION}/\${CONTAINER}:\${VERSION} ]; then
    echo ""
    echo "Note: You cannot manually update the container as you are using the CVMFS version."
    echo "      The container will automatically update every 24 hours."
    echo "      You can override this by setting the '--no-cvmfs' flag, which will"
    echo "      instantiate a local version."
    echo "      This is only recommended for expert usage."
    echo ""
    echo "This will only upgrade the eic-shell script itself."
    echo ""
  fi
  FLAGS="-p \${PREFIX} -v \${VERSION}"
  if [ ! -z \${TMPDIR} ]; then
    FLAGS="\${FLAGS} -t \${TMPDIR}"
  fi
  if [ ! -z \${DISABLE_CVMFS_USAGE} ]; then
    FLAGS="\${FLAGS} --no-cvmfs"
  fi
  curl -L https://github.com/eic/eic-shell/raw/main/install.sh \
    | bash -s -- \${FLAGS}
  echo "eic-shell upgrade sucessful"
  exit 0
fi

export EIC_SHELL_PREFIX=$PREFIX/local
## bind paths: those determined at installation, and those in the environment
## when eic-shell is started (SINGULARITY_BINDPATH, or APPTAINER_BINDPATH)
BINDPATH="$BINDPATH"
IFS=, read -r -a RUNTIME_BINDPATH <<< "\${SINGULARITY_BINDPATH:-},\${APPTAINER_BINDPATH:-}"
for path in "\${RUNTIME_BINDPATH[@]}"; do
  ## only add each entry once
  if [ -n "\$path" ] && [[ ",\$BINDPATH," != *,"\$path",* ]]; then
    BINDPATH="\${BINDPATH:+\$BINDPATH,}\$path"
  fi
done
export APPTAINER_BINDPATH="\$BINDPATH"
export SINGULARITY_BINDPATH="\$BINDPATH"
if [ \$# -eq 0 ]; then
  exec \${SINGULARITY:-$SINGULARITY} exec \${SINGULARITY_OPTIONS:-} \${SIF:-$SIF} eic-shell
else
  ## In existing container images, /opt/local/bin/eic-shell executes 'exec bash -c "\$@"',
  ## which drops trailing arguments for multi-argument commands (e.g. eic-shell -- cmake --build ...).
  ## To maintain compatibility with existing and older images, we initialize the environment
  ## (. /etc/eic-env.sh from eic/containers) and dispatch directly:
  ## evaluate single-string commands via eval, or execute multi-token argument lists verbatim.
  ## Note: keep in sync with containers/eic/eic-shell in eic/containers (see eic/containers#519).
  exec \${SINGULARITY:-$SINGULARITY} exec \${SINGULARITY_OPTIONS:-} \${SIF:-$SIF} bash --norc --noprofile -c '. /etc/eic-env.sh && if [ \$# -eq 1 ]; then eval "\$1"; else "\$@"; fi' -- "\$@"
fi
EOF

  chmod +x eic-shell

  echo " - Created custom eic-shell excecutable"
}

function install_docker() {
  ## check for docker install
  DOCKER=$(which docker)
  if [ -z ${DOCKER} ]; then
    echo "ERROR: no docker install found, docker is required for the docker-based install"
  fi
  echo " - Found docker at ${DOCKER}"

  IMG=${ORGANIZATION}/${CONTAINER}:${VERSION}
  if [ -n "${EIC_SHELL_SKIP_PULL:-}" ] && docker image inspect ${IMG} >/dev/null 2>&1; then
    echo " - Using existing image ${IMG}"
  else
    docker pull ${IMG}
  fi
  echo " - Deployed ${CONTAINER} image: ${IMG}"

  ## We want to make sure the root directory of the install directory
  ## is always bound. We also check for the existence of a few standard
  ## locations (/Volumes /Users /tmp) and bind those too if found
  echo " - Determining mount paths"
  PREFIX_ROOT="/$(realpath $PREFIX | cut -d "/" -f2)"
  MOUNT=""
  echo "   --> $PREFIX_ROOT"
  for dir in /Volumes /Users /tmp; do
    ## only add directories once
    if [[ ${MOUNT} =~ $(basename $dir) ]]; then
      continue
    fi
    if [ -d $dir ]; then
      echo "   --> $dir"
      MOUNT="$MOUNT -v $dir:$dir"
    fi
  done
  echo " - Docker mount directive: '$MOUNT'"
  PLATFORM_FLAG=''
  if [ `uname -m` = 'arm64' ]; then
    PLATFORM_FLAG='--platform linux/amd64'
    echo " - Additional platform flag to run on arm64"
  fi

  ## create a new top-level eic-shell launcher script
  ## that sets the EIC_SHELL_PREFIX and then starts docker
cat << EOF > eic-shell
#!/bin/bash

## capture environment setup for upgrades
CONTAINER=$CONTAINER
TMPDIR=$TMPDIR
VERSION=$VERSION
PREFIX=$PREFIX
DISABLE_CVMFS_USAGE=${DISABLE_CVMFS_USAGE}

function print_the_help {
  echo "USAGE:  ./eic-shell [OPTIONS] [ -- COMMAND ]"
  echo "OPTIONAL ARGUMENTS:"
  echo "          -u,--upgrade    Upgrade the container to the latest version"
  echo "          --noX           Disable X11 forwarding on macOS"
  echo "          -h,--help       Print this message"
  echo ""
  echo "  Start the eic-shell containerized software environment (Docker version)."
  echo ""
  echo "EXAMPLES: "
  echo "  - Start an interactive shell: ./eic-shell" 
  echo "  - Upgrade the container:      ./eic-shell --upgrade"
  echo "  - Execute a single command:   ./eic-shell -- <COMMAND>"
  echo ""
  exit
}

UPGRADE=
NOX=
while [ \$# -gt 0 ]; do
  key=\$1
  case \$key in
    -u|--upgrade)
      UPGRADE=1
      shift
      ;;
    --noX)
      NOX=1
      shift
      ;;
     -h|--help)
      print_the_help
      exit 0
      ;;
    --)
      shift
      break
      ;;
    *)
      echo "ERROR: unknown argument: \$key"
      echo "use --help for more info"
      exit 1
      ;;
  esac
done

if [ x\${DISPLAY} == "x" ] ; then
  echo "No X11 display detected, disabling X11" >&2
  NOX=1
fi

if [ ! -z \${UPGRADE} ]; then
  echo "Upgrading eic-shell..."
  docker pull $IMG || exit 1
  echo "eic-shell upgrade sucessful"
  exit 0
fi
EOF

  if [ `uname -s` = 'Darwin' ]; then
      echo 'if [ ! ${NOX} ]; then' >> eic-shell
      echo ' nolisten=`defaults find nolisten_tcp | grep nolisten | head -n 1 | awk ' "'{print" '$3}'"'" '|cut -b 1 `' >> eic-shell
      echo ' [[ $nolisten -ne 0 ]] && echo "For X support: In XQuartz settings --> Security --> enable \"Allow connections from network clients\" and restart (should be only once)." >&2' >> eic-shell
      ## getting the following single and double quotes, escapes and backticks right was a nightmare
      ## But with a heredoc it was worse
      echo '  xhost +localhost >&2' >> eic-shell
      echo '  dispnum=`ps -e |grep Xquartz | grep listen | grep -v xinit |awk ' "'{print" '$5}'"'" '`' >> eic-shell
      echo '  XSTUFF="-e DISPLAY=host.docker.internal${dispnum} -v /tmp/.X11-unix:/tmp/.X11-unix"' >> eic-shell
      echo 'fi' >> eic-shell
  fi
  ## -it on a terminal; -i for piped stdin; none for captured output (-t adds CRLF, -i blocks)
  echo 'STDIO=; [ -t 0 ] || STDIO=-i; [ -t 0 ] && [ -t 1 ] && STDIO=-it' >> eic-shell
  echo 'if [ $# -eq 0 ]; then' >> eic-shell
  echo "  exec docker run $PLATFORM_FLAG \${DOCKER_OPTIONS:-} $MOUNT \$XSTUFF -w=$PWD \$STDIO --rm -e EIC_SHELL_PREFIX=$PREFIX/local $IMG eic-shell" >> eic-shell
  echo 'else' >> eic-shell
  echo '  ## In existing container images, /opt/local/bin/eic-shell executes '\''exec bash -c "$@"\'\'',' >> eic-shell
  echo '  ## which drops trailing arguments for multi-argument commands (e.g. eic-shell -- cmake --build ...).' >> eic-shell
  echo '  ## To maintain compatibility with existing and older images, we initialize the environment' >> eic-shell
  echo '  ## (. /etc/eic-env.sh from eic/containers) and dispatch directly:' >> eic-shell
  echo '  ## evaluate single-string commands via eval, or execute multi-token argument lists verbatim.' >> eic-shell
  echo '  ## Note: keep in sync with containers/eic/eic-shell in eic/containers (see eic/containers#519).' >> eic-shell
  echo "  exec docker run $PLATFORM_FLAG \${DOCKER_OPTIONS:-} $MOUNT \$XSTUFF -w=$PWD \$STDIO --rm -e EIC_SHELL_PREFIX=$PREFIX/local $IMG bash --norc --noprofile -c '. /etc/eic-env.sh && if [ \$# -eq 1 ]; then eval \"\$1\"; else \"\$@\"; fi' -- \"\$@\"" >> eic-shell
  echo 'fi' >> eic-shell

  chmod +x eic-shell
  echo " - Created custom eic-shell excecutable"
}

## detect OS
OS=`uname -s`
CPU=`uname -m`
case ${OS} in
  Linux)
    echo " - Detected OS: Linux"
    echo " - Detected CPU: $CPU"
    if [ "$CPU" = "arm64" ] || [ "$FORCE_DOCKER" = "true" ]; then
      install_docker
    else
      install_singularity
    fi
    ;;
  Darwin)
    echo " - Detected OS: MacOS"
    echo " - Detected CPU: $CPU"
    install_docker
    ;;
  *)
    echo "ERROR: OS '${OS}' not currently supported"
    exit 1
    ;;
esac

popd
echo "Environment setup succesfull"
echo "You can start the development environment by running './eic-shell'"
