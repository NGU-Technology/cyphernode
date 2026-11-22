#!/bin/sh

. ./trace.sh
. ./sendtobitcoinnode.sh

# The watching wallets are descriptor wallets: legacy wallets, importaddress
# and importmulti were removed in Bitcoin Core v30.  Watched addresses are
# imported as addr() descriptors with importdescriptors, "timestamp":"now"
# being the equivalent of the old "rescan":false.
#
# If the descriptor import fails at the RPC level (e.g. a node still running
# legacy watching wallets), we fall back to the legacy RPCs.

addr_descriptor_requests() {
  trace "[Entering addr_descriptor_requests()]"

  # Builds the importdescriptors requests array for a list of addresses (one
  # per line).  Descriptors need a checksum: we get it from getdescriptorinfo,
  # in one batch call for all the addresses.

  local addresses=${1}
  local label=${2}

  local batch
  batch=$(echo "${addresses}" | jq -Rnc '[inputs | select(length > 0) | {"id":., "method":"getdescriptorinfo", "params":["addr(" + . + ")"]}]')

  local result
  result=$(send_batch_to_bitcoin_node "${WATCHER_BTC_NODE_RPC_URL}/${WATCHER_BTC_NODE_DEFAULT_WALLET}" "${WATCHER_BTC_NODE_RPC_CFG}" "${batch}")
  local returncode=$?
  trace_rc ${returncode}

  if [ "${returncode}" -eq 0 ]; then
    result=$(echo "${result}" | jq -ec --arg lbl "${label}" 'if type == "array" and length > 0 and all(.[]; .error == null and .result.descriptor != null) then [.[] | {"desc":.result.descriptor, "timestamp":"now", "label":$lbl}] else error("getdescriptorinfo failed") end' 2> /dev/null)
    returncode=$?
    trace_rc ${returncode}
  fi

  if [ "${returncode}" -ne 0 ]; then
    trace "[addr_descriptor_requests] Can't build descriptors: ${result}"
  fi

  echo "${result}"

  return ${returncode}
}

importdescriptors_rpc() {
  trace "[Entering importdescriptors_rpc()]"

  local walletname=${1}
  local requests=${2}

  local result
  result=$(send_to_watcher_node_wallet "${walletname}" "{\"method\":\"importdescriptors\",\"params\":[${requests}]}")
  local returncode=$?
  trace_rc ${returncode}

  if [ "${returncode}" -eq 0 ]; then
    # importdescriptors reports failures per descriptor, not in the RPC error
    echo "${result}" | jq -e '.result | type == "array" and length > 0 and all(.[]; .success == true)' > /dev/null
    returncode=$?
    trace_rc ${returncode}
    if [ "${returncode}" -ne 0 ]; then
      trace "[importdescriptors_rpc] Import failed: ${result}"
    fi
  fi

  echo "${result}"

  return ${returncode}
}

importaddress_rpc() {
  trace "[Entering importaddress_rpc()]"

  local address=${1}
  local label=${2}
  if [ -z "${label}" ]; then
    label="null"
  fi

  local result
  local returncode
  result=$(addr_descriptor_requests "${address}" "${label}") \
  && result=$(importdescriptors_rpc "${WATCHER_BTC_NODE_DEFAULT_WALLET}" "${result}")
  returncode=$?
  trace_rc ${returncode}

  if [ "${returncode}" -ne 0 ]; then
    trace "[importaddress_rpc] Descriptor import failed, trying legacy importaddress"
    local data='{"method":"importaddress","params":{"address":"'${address}'","label":"'${label}'","rescan":false}}'
    result=$(send_to_watcher_node "${data}")
    returncode=$?
    trace_rc ${returncode}
  fi

  echo "${result}"

  return ${returncode}
}

importmulti_rpc() {
  trace "[Entering importmulti_rpc()]"

  local walletname=${1}
  local label=${2}

  # ${3} looks like:
  # {"addresses":[{"address":"2N6Q9kBcLtNswgMSLSQ5oduhbctk7hxEJW8"},{"address":"2NFLhFghAPKEPuZCKoeXYYxuaBxhKXbmhBV"}]}

  local result
  local returncode
  result=$(addr_descriptor_requests "$(echo "${3}" | jq -r ".addresses[].address")" "${label}") \
  && result=$(importdescriptors_rpc "${walletname}" "${result}")
  returncode=$?
  trace_rc ${returncode}

  if [ "${returncode}" -ne 0 ]; then
    trace "[importmulti_rpc] Descriptor import failed, trying legacy importmulti"

    local addresses=$(echo "${3}" | jq ".addresses" | tr -d '\n ')
    # [{"address":"2N6Q..."},...] -> [{"scriptPubKey":{"address":"2N6Q..."},"timestamp":"now","watchonly":true,"label":"xpub"},...]
    addresses=$(echo "${addresses}" | sed "s/\"address\"/\"scriptPubKey\":\{\"address\"/g" | sed "s/}/},\"timestamp\":\"now\",\"watchonly\":true,\"label\":\"${label}\"}/g")

    local rpcstring="{\"method\":\"importmulti\",\"params\":[${addresses},{\"rescan\":false}]}"
    result=$(send_to_watcher_node_wallet "${walletname}" "${rpcstring}")
    returncode=$?
    trace_rc ${returncode}
  fi

  echo "${result}"

  return ${returncode}
}
