#!/bin/sh

# Source local config file if it exists
STU_AGENT_DIR="${STU_AGENT_DIR:-$HOME/stu-agent}"
if [ -f "$STU_AGENT_DIR/config" ]; then
	source $STU_AGENT_DIR/config
fi

AI_HELPERS_REPO="${AI_HELPERS:-https://github.com/openshift-eng/ai-helpers.git}"
PULL_SECRET="${PULL_SECRET:-$STU_AGENT_DIR/pull-secret.json}"

# Configure agent
STU_AGENT="${STU_AGENT:-opencode}"
STU_AGENT_ENGINE="${STU_AGENT_ENGINE:-podman}"
STU_AGENT_PROVIDER="${STU_AGENT_PROVIDER:-vertex}"
STU_AGENT_CONTAINER_NAME="${STU_AGENT_CONTAINER_NAME:-stuagent}"

# Configure Vertex provider
VERTEX_PROJECT_ID="${VERTEX_PROJECT_ID:-}"
VERTEX_REGION="${VERTEX_REGION:-}"
export CLOUDSDK_CONFIG="$STU_AGENT_DIR/gcloud"

# Configure custom provider
STU_AGENT_PROVIDER_KEY="${STU_AGENT_PROVIDER_KEY:-}"

usage() {
	echo "Usage: $(basename $0) [build|auth|help]"
}

auth() {
	# Authenticate to gcloud
	gcloud init --project "$VERTEX_PROJECT_ID"
	gcloud auth application-default login
	gcloud auth application-default set-quota-project cloudability-it-gemini
}

build() {
	if [ ! -f $XDG_RUNTIME_DIR/containers/auth.json ]; then
		mkdir -p $XDG_RUNTIME_DIR/containers
		cp $PULL_SECRET $XDG_RUNTIME_DIR/containers/auth.json
	fi
	if [ ! -d $STU_AGENT_DIR/src/ai-helpers ]; then
		git clone $AI_HELPERS_REPO $STU_AGENT_DIR/src/ai-helpers
	fi
	cd $STU_AGENT_DIR/src
	podman build -f images/Dockerfile -t stu-agent --build-arg USER_UID="$(id -u)" .
}

case "${1-}" in
	"auth")
		auth
		exit
	;;
	"build")
		build
		exit
	;;
	"help")
		usage
		exit
	;;
esac

if [[ "$PWD" == "$HOME" ]]; then
	echo "You should not use $(basename $0) on your home directory"
	usage
	exit 1
fi

case "${STU_AGENT_PROVIDER}" in
	"vertex")
		if [ -z "$VERTEX_PROJECT_ID" ]; then
			echo "You must set VERTEX_PORJECT_ID envornmnet variable"
			usage
			exit 1
		fi

		if [ -z "$VERTEX_REGION" ]; then
			echo "You must set VERTEX_REGION envornmnet variable"
			usage
			exit 1
		fi
	;;
esac

AGENT_DEFAULT_ARGS=""
AGENT_ENV=""
AGENT_MOUNTS=""
case "${STU_AGENT_ENGINE-}/${STU_AGENT-}/${STU_AGENT_PROVIDER-}" in
	"openshell/opencode/custom")
		AGENT_DEFAULT_ARGS="."
		AGENT_MOUNTS="${AGENT_MOUNTS},{\"type\":\"bind\",\"source\":\"$STU_AGENT_DIR/opencode-custom\",\"target\":\"/home/agent/.config/opencode\",\"read_only\":false,\"selinux_label\":\"shared\"}"
	;;
	"podman/claude/vertex")
		AGENT_DEFAULT_ARGS="claude"
		AGENT_ENV=" -e CLAUDE_CODE_USE_VERTEX=1 \
			    -e CLOUD_ML_REGION=$VERTEX_REGION \
			    -e ANTHROPIC_VERTEX_PROJECT_ID=$VERTEX_PROJECT_ID \
			    -e CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS=1"
		AGENT_MOUNTS=" -v $STU_AGENT_DIR/gcloud:/home/agent/.config/gcloud:ro,z"
	;;
	"podman/opencode/vertex")
		AGENT_DEFAULT_ARGS="."
		AGENT_ENV=" -e GOOGLE_APPLICATION_CREDENTIALS=/home/agent/.config/gcloud/application_default_credentials.json \
			    -e GOOGLE_CLOUD_PROJECT=$VERTEX_PROJECT_ID \
			    -e VERTEX_LOCATION=$VERTEX_REGION"
		AGENT_MOUNTS=" -v $STU_AGENT_DIR/gcloud:/home/agent/.config/gcloud:ro,z"
	;;
	"podman/opencode/custom")
		AGENT_DEFAULT_ARGS="."
		AGENT_ENV=" -e STU_AGENT_PROVIDER_KEY=$STU_AGENT_PROVIDER_KEY"
		AGENT_MOUNTS=" -v $STU_AGENT_DIR/opencode-custom:/home/agent/.config/opencode:z "
	;;
	*)
		echo "Unsupported configuration: ${STU_AGENT_ENGINE-}/${STU_AGENT-}/${STU_AGENT_PROVIDER-}"
		exit 1
	;;
esac

# Configure Go cache
if [[ -n "$AGENT_CONTAINER_GO_CACHE" ]]; then
	case "${STU_AGENT_ENGINE}" in
		"openshell")
			AGENT_MOUNTS="${AGENT_MOUNTS},{\"type\":\"bind\",\"source\":\"${AGENT_CONTAINER_GO_CACHE}\",\"target\":\"/go/.cache\",\"read_only\":false,\"selinux_label\":\"shared\"}"
		;;
		"podman")
			AGENT_MOUNTS="${AGENT_MOUNTS} -v $AGENT_CONTAINER_GO_CACHE:/go/.cache:z"
		;;
	esac
fi


case "${STU_AGENT_ENGINE}" in
	"openshell")
		openshell sandbox create --tty \
			--name "${STU_AGENT_CONTAINER_NAME,,}" \
			--from stu-agent:latest \
			--provider stuagent \
			--policy ${STU_AGENT_DIR}/src/openshell/policies/agent.yaml \
			--driver-config-json "{\"podman\":{\"mounts\":[{\"type\":\"bind\",\"source\":\"${PWD}\",\"target\":\"/workspace/src\",\"read_only\":false,\"selinux_label\":\"shared\"}${AGENT_MOUNTS}]}}" \
			--no-keep \
			-- "$STU_AGENT" "${@:-$AGENT_DEFAULT_ARGS}"
		exit $?
	;;
	"podman")
		podman run -it --rm \
			--name "$STU_AGENT_CONTAINER_NAME" \
			$AGENT_ENV \
			$AGENT_MOUNTS \
			-v $PWD:/workspace:z \
			-w /workspace \
			--userns=keep-id \
			--entrypoint="$STU_AGENT" \
			stu-agent "${@:-$AGENT_DEFAULT_ARGS}"
		exit $?
	;;
esac
