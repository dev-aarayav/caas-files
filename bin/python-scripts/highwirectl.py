
#!/usr/bin/python3
"""
Highwire VIP and Pool Management Script

This script provides functionality to create, list, and manage Highwire VIPs (Virtual IP addresses) 
and Pools through the Highwire API. It has been refactored to provide comprehensive management 
capabilities.

Main Features:
- Create new VIPs and Pools with specified names and ports
- List existing VIPs across all environments or from a specific environment with IP, ID, and environment details
- Delete VIPs and Pools by ID
- Validate IP availability before creation
- Attach VIPs to existing pools
- List worker nodes and their IPs from Rancher clusters

Usage Examples:
  # Create a VIP and Pool for a Rancher cluster (pool members automatically populated from worker nodes)
  python create-highwire-loadbalancer.py create --loadbalancer-name myservice-lb --loadbalancer-port 8080 --highwire-environment amr_folsom_external --rancher-cluster-name my-cluster

  # Create with additional manual pool members
  python create-highwire-loadbalancer.py create --loadbalancer-name myservice-lb --loadbalancer-port 8080 --highwire-environment amr_folsom_external --rancher-cluster-name my-cluster --pool-members 10.1.1.100:8080 10.1.1.101

  # Create with a specific VIP IP address
  python create-highwire-loadbalancer.py create --loadbalancer-name myservice-lb --vip-port 8080 --pool-port 8080 --highwire-environment amr_folsom_external --rancher-cluster-name my-cluster --vip-ip 10.1.1.50

  # List all VIPs across all environments
  python create-highwire-loadbalancer.py list-vips

  # List VIPs from a specific environment  
  python create-highwire-loadbalancer.py list-vips --environment-id 123

  # List worker nodes in a Rancher cluster
  python create-highwire-loadbalancer.py list-nodes --rancher-cluster-name my-cluster

  # Delete a VIP and/or Pool
  python create-highwire-loadbalancer.py delete --vip-id 12345 --pool-id 67890

Requirements:
- Environment variables: HIGHWIRE_USERNAME, HIGHWIRE_PASSWORD, RANCHER_URL, RANCHER_TOKEN
- Valid Highwire API access
- Valid Rancher access
"""

import os
import json
import requests
import warnings
import time


# Global configuration
BASE_URL = "https://highwire-api.intel.com"
HEADERS = {"Content-Type": "application/json", "accept": "application/json"}
DOMAIN = "amr"
USER_GROUP = 1545


def log_message(message):
    """Simple logging function"""
    print(f"[LOG] {message}")

def get_rancher_config():
    """
    Gets Rancher configuration from environment variables
        RETURNS:    Dict - Rancher config with url and token, or None on failure
    """
    rancher_url = os.environ.get("RANCHER_URL", '')
    rancher_token = os.environ.get("RANCHER_TOKEN", '')
    
    if not rancher_url or not rancher_token:
        log_message("Error: RANCHER_URL and RANCHER_TOKEN environment variables are required")
        return None
    
    return {
        "url": rancher_url.rstrip('/'),  # Remove trailing slash
        "token": rancher_token
    }

def get_rancher_cluster_id(rancher_config, cluster_name):
    """
    Gets the cluster ID for a given cluster name from Rancher
        INPUT:      Dict - Rancher config, String - Cluster name
        RETURNS:    String - Cluster ID or None if not found
    """
    headers = {
        "Authorization": f"Bearer {rancher_config['token']}",
        "Content-Type": "application/json"
    }
    
    clusters_url = f"https://{rancher_config['url']}/v3/clusters?name={cluster_name}"
    
    try:
        response = requests.get(clusters_url, headers=headers, verify=False)
        response.raise_for_status()
        
        clusters_data = response.json()
        
        for cluster in clusters_data.get('data', []):
            if cluster.get('name') == cluster_name:
                log_message(f"Found cluster '{cluster_name}' with ID: {cluster['id']}")
                return cluster['id']
        
        log_message(f"Cluster '{cluster_name}' not found")
        return None
        
    except requests.exceptions.RequestException as e:
        log_message(f"Error connecting to Rancher API: {str(e)}")
        return None

def get_pool_member_nodes(rancher_config, cluster_name):
    """
    Gets appropriate nodes for load balancer pool members based on cluster composition.
    Logic:
    - If cluster has more than 3 Linux worker nodes, use only Linux worker nodes
    - If cluster has only Windows worker nodes, use control plane nodes (Linux)
    - Otherwise, use all available worker nodes
    
        INPUT:      Dict - Rancher config, String - Cluster name  
        RETURNS:    List - List of dicts with node info {name, internal_ip, external_ip, os_type, roles} or None on failure
    """
    # First get the cluster ID
    cluster_id = get_rancher_cluster_id(rancher_config, cluster_name)
    if not cluster_id:
        return None
    
    headers = {
        "Authorization": f"Bearer {rancher_config['token']}",
        "Content-Type": "application/json"
    }
    
    nodes_url = f"https://{rancher_config['url']}/v3/nodes?clusterId={cluster_id}"
    
    try:
        response = requests.get(nodes_url, headers=headers, verify=False)
        response.raise_for_status()
        
        nodes_data = response.json()
        all_nodes = []
        worker_nodes = []
        control_plane_nodes = []
        linux_worker_nodes = []
        windows_worker_nodes = []

        # First pass: collect and categorize all nodes
        for node in nodes_data.get('data', []):
            is_worker = node.get('worker', False)
            is_control_plane = node.get('controlPlane', False)
            
            # Get OS type from labels (default to linux if not specified)
            os_type = node.get('labels', {}).get('kubernetes.io/os', 'linux')
            
            node_info = {
                'name': node.get('nodeName', 'unknown'),
                'hostname': node.get('hostname', 'unknown'),
                'internal_ip': None,
                'external_ip': None,
                'status': node.get('state', 'unknown'),
                'os_type': os_type,
                'roles': {
                    'worker': is_worker,
                    'control_plane': is_control_plane
                }
            }
                
            # Extract IP addresses from different possible locations
            # Try from status.addresses first
            addresses = node.get('status', {}).get('addresses', [])
            for addr in addresses:
                addr_type = addr.get('type', '')
                addr_value = addr.get('address', '')
                
                if addr_type == 'InternalIP':
                    node_info['internal_ip'] = addr_value
                elif addr_type == 'ExternalIP':
                    node_info['external_ip'] = addr_value
            
            # If no internal IP found in status, try other locations
            if not node_info['internal_ip']:
                # Try from ipAddress field
                if node.get('ipAddress'):
                    node_info['internal_ip'] = node.get('ipAddress')
                # Try from internalNodeStatus
                elif node.get('internalNodeStatus', {}).get('addresses'):
                    for addr in node.get('internalNodeStatus', {}).get('addresses', []):
                        if addr.get('type') == 'InternalIP':
                            node_info['internal_ip'] = addr.get('address')
                            break
            
            all_nodes.append(node_info)
            
            # Categorize nodes
            if is_worker:
                worker_nodes.append(node_info)
                if os_type == 'linux':
                    linux_worker_nodes.append(node_info)
                elif os_type == 'windows':
                    windows_worker_nodes.append(node_info)
                    
            if is_control_plane:
                control_plane_nodes.append(node_info)
        
        # Implement selection logic
        selected_nodes = []
        selection_reason = ""
        
        # Count Linux worker nodes
        linux_worker_count = len(linux_worker_nodes)
        windows_worker_count = len(windows_worker_nodes)
        total_worker_count = len(worker_nodes)
        
        log_message(f"Cluster '{cluster_name}' analysis:")
        log_message(f"  Linux worker nodes: {linux_worker_count}")
        log_message(f"  Windows worker nodes: {windows_worker_count}")
        log_message(f"  Control plane nodes: {len(control_plane_nodes)}")
        
        if linux_worker_count >= 2:
            # Use only Linux worker nodes
            selected_nodes = linux_worker_nodes
            selection_reason = f"Using {linux_worker_count} Linux worker nodes (at least 2 available)"
        elif total_worker_count > 0 and linux_worker_count == 0:
            # Only Windows worker nodes exist, use control plane nodes
            selected_nodes = control_plane_nodes
            selection_reason = f"Using {len(control_plane_nodes)} control plane nodes (only Windows worker nodes available)"
        else:
            return selected_nodes
        
        log_message(f"Selection decision: {selection_reason}")
        
        if selected_nodes:
            log_message(f"Selected {len(selected_nodes)} nodes for pool members:")
            for node in selected_nodes:
                role_desc = "worker" if node['roles']['worker'] else "control-plane"
                log_message(f"  Node: {node['name']} ({node['os_type']}, {role_desc}), Internal IP: {node['internal_ip']}, External IP: {node['external_ip']}")
        else:
            log_message(f"No suitable nodes found in cluster '{cluster_name}'")
        
        return selected_nodes
        
    except requests.exceptions.RequestException as e:
        log_message(f"Error fetching nodes from Rancher API: {str(e)}")
        return None

def get_highwire_auth():
    """
    Logs into Highwire using credentials from environment variables
        RETURNS:    String - API token or None on failure
    """
    username = os.environ.get("HIGHWIRE_USERNAME", '')
    password = os.environ.get("HIGHWIRE_PASSWORD", '')
    
    if not username or not password:
        log_message("Error: HIGHWIRE_USERNAME and HIGHWIRE_PASSWORD environment variables are required")
        return None
    
    # Set Values
    auth_url = BASE_URL + '/v1/login'
    body = {
        "domain": DOMAIN,
        "username": username.replace(" ", ""),
        "password": password.replace(" ", "")
    }
    
    # Call auth endpoint with post
    warnings.filterwarnings('ignore')
    warnings.warn('The error is: Unverified HTTPS request.')
    response = requests.post(auth_url, data=json.dumps(body), headers=HEADERS, verify=False)
    
    try:
        response.raise_for_status()
    except requests.exceptions.HTTPError as e:
        log_message("Error Getting Auth Token")
        log_message(str(e))
        return None
    
    # Parse response
    res = response.json()
    if not res or 'apiToken' not in res:
        log_message("Error Getting Auth Token: apiToken not found")
        return None
    
    api_token = res['apiToken']
    log_message(f"Authentication successful to highwire")
    return api_token

def list_all_vips(api_token, environment_id=None):
    """
    List VIPs using the existing get_vips function
        INPUT:      String - API token, String - Optional environment ID
        RETURNS:    List - List of VIPs with environment info or None on failure
    """
    vips = get_vips(api_token, environment_id)
    
    if vips is None:
        log_message(f"Failed to retrieve VIPs from environment")
        return None
    
    # Display VIPs in a formatted table
    print("\nHighwire VIPs:")
    print("-" * 120)
    print(f"{'ID':<8} {'Name':<50} {'IP Address':<15} {'Port':<8} {'Environment':<20}")
    print("-" * 120)
    
    for vip in vips:
        vip_id = str(vip.get('id', 'N/A'))
        vip_name = str(vip.get('name', 'N/A'))
        vip_ip = str(vip.get('ip', 'N/A'))
        vip_port = str(vip.get('port', 'N/A'))
        env_name = str(vip.get('environment', 'N/A'))[:19]
        
        print(f"{vip_id:<8} {vip_name:<50} {vip_ip:<15} {vip_port:<8} {env_name:<20}")
    
    print("-" * 120)
    print(f"Total VIPs: {len(vips)}")

def list_all_pools(api_token, environment_id=None):
    """
    List Pools using the existing get_pools function
        INPUT:      String - API token, String - Optional environment ID
        RETURNS:    List - List of Pools with environment info or None on failure
    """
    pools = get_pools(api_token, environment_id)
    
    if pools is None:
        log_message(f"Failed to retrieve pools from environment")
        return None

    # Display Pools in a formatted table
    print("\nHighwire Pools:")
    print("-" * 120)
    print(f"{'ID':<8} {'Name':<50} {'Environment':<20}")
    print("-" * 120)
    
    for pool in pools:
        pool_id = str(pool.get('id', 'N/A'))
        pool_name = str(pool.get('name', 'N/A'))
        pool_env = str(pool.get('environment', 'N/A'))[:19]
        
        print(f"{pool_id:<8} {pool_name:<50} {pool_env:<20}")
    
    print("-" * 120)
    print(f"Total Pools: {len(pools)}")

def update_pool(api_token, pool_id, pool_members=None):
    """
    Updates an existing pool in Highwire
        INPUT:      String - API token, Int - Pool ID, List - Pool members (optional)
        RETURNS:    Dict - Updated pool object or None on failure
    """
    pool_url = f"{BASE_URL}/v1/ltm/pools/{pool_id}?apiToken={api_token}"
    
    # Build the request body with only the fields to update
    body = {}
    
    if pool_members is not None:
        body["members"] = pool_members
    
    # If no updates provided, return error
    if not body:
        log_message("Error: No update parameters provided")
        return None
    
    cookies = {"apiToken": api_token}
    
    # Send PUT request to update pool
    response = requests.put(pool_url, data=json.dumps(body), headers=HEADERS, verify=False, cookies=cookies)
    try:
        response.raise_for_status()
    except requests.exceptions.HTTPError as e:
        log_message(f"Error Updating Pool: {str(e)}")
        return None
    
    # Parse response
    res = response.json()
    if 'id' not in res:
        log_message("Error Updating Pool: No pool ID returned")
        return None
    
    log_message(f"Successfully updated pool with ID: {pool_id}")
    return res

def create_pool(api_token, pool_name, env_number, pool_members=None):
    """
    Creates a new pool in Highwire
        INPUT:      String - API token, String - Pool name, Int - Environment number, List - Pool members
        RETURNS:    Dict - Created pool object or None on failure
    """
    pool_url = f"{BASE_URL}/v1/ltm/pools?apiToken={api_token}"
    
    # Default pool members if none provided
    if pool_members is None:
        pool_members = []

    body = {
        "name": pool_name,
        "environment": env_number,
        "userGroup": USER_GROUP,
        "members": pool_members[0:10],#TODO: why only 10 ? ask highwire team
    }
    
    cookies = {"apiToken": api_token}
    
    # Send POST request to create pool
    response = requests.post(pool_url, data=json.dumps(body), headers=HEADERS, verify=False, cookies=cookies)
    try:
        # This status code is returned when pool exists
        if response.status_code == 409:
            pools = get_pools(api_token, env_number)
            for pool in pools:
                if pool_name in pool['name']:
                    log_message(f"Pool already exists with name: {pool['name']} and id: {pool['id']}")                  
                    return pool, 0

        response.raise_for_status()
    except requests.exceptions.HTTPError as e:
        log_message(f"Error Creating Pool: {str(e)}")
        return None
    
    # Parse response
    res = response.json()
    if 'id' not in res:
        log_message("Error Creating Pool: No pool ID returned")
        return None
    
    log_message(f"Successfully created pool: {pool_name} with ID: {res['id']}")
    return res, 30

def create_vip(api_token, vip_name, port, env_number, pool_id=None, vip_ip=None):
    """
    Creates a new VIP (Virtual Server) in Highwire
        INPUT:      String - API token, String - VIP name, Int - Port, Int - Environment number, Int - Pool ID (optional), String - VIP IP (optional)
        RETURNS:    Dict - Created VIP object or None on failure
    """
    vip_url = f"{BASE_URL}/v1/ltm/virtualServers?apiToken={api_token}"
    
    body = {
        "name": vip_name,
        "port": int(port),
        "environment": int(env_number),
        "userGroup": USER_GROUP,
    }
    
    # Set IP type and IP based on whether vip_ip is provided
    if vip_ip:
        body["ipType"] = "existing"
        body["ip"] = vip_ip
        log_message(f"Using existing IP: {vip_ip}")
    else:
        body["ipType"] = "private"
        log_message("Using private IP assignment")

    # Add pool if provided
    if pool_id:
        body["pool"] = pool_id
    
    cookies = {"apiToken": api_token}
    
    # Send POST request to create VIP
    response = requests.post(vip_url, data=json.dumps(body), headers=HEADERS, verify=False, cookies=cookies)
    try:
        if response.status_code == 409:
           vips = get_vips(api_token, env_number)
           for vip in vips:
               if vip_name in vip['name']:
                log_message(f"VIP already exists with name: {vip['name']} and id: {vip['id']}")
                return vip

        response.raise_for_status()
    except requests.exceptions.HTTPError as e:
        log_message(f"Error Creating VIP: {str(e)}")
        return None
    
    # Parse response
    res = response.json()
    if 'id' not in res:
        log_message("Error Creating VIP: No VIP ID returned")
        return None
    
    log_message(f"Successfully created VIP: {vip_name} with ID: {res['id']}")
    return res

def create_vip_and_pool(api_token, name, vip_port, pool_port, environment, pool_members=None, vip_ip=None):
    """
    Creates a complete VIP and Pool setup given a name and port
        INPUT:      String - API token, String - Base name for VIP and Pool, Int - VIP Port, String - Environment name, String - Pool members (optional), String - VIP IP (optional)
        RETURNS:    Dict - Contains created VIP and Pool objects or None on failure
    """    
    # Create pool first
    pool_name = f"{name}-{pool_port}"
    pool, wait_time = create_pool(api_token, pool_name, environment, pool_members)
    if not pool:
        log_message(f"Failed to create pool for {name}")
        return None
    
    log_message("Waiting for pool to be created or updated")
    time.sleep(wait_time)

    # Create VIP and associate it with the pool
    vip_name = f"{name}-{vip_port}"
    vip = create_vip(api_token, vip_name, vip_port, environment, pool['id'], vip_ip)
    if not vip:
        log_message(f"Failed to create VIP for {name}")
        return None
    
    result = {
        "vip": vip,
        "pool": pool,
        "environment": environment
    }
    
    log_message(f"Successfully created VIP and Pool setup for '{name}'")
    return result

def get_pools(api_token, env_number=None):
    """
    Gets all available pools for a given environment
        INPUT:      String - API token, Int - Environment number
        RETURNS:    List - List of pools or None on failure
    """
    pools_url = f"{BASE_URL}/v1/ltm/pools?apiToken={api_token}"
    if env_number:
        pools_url = f"{BASE_URL}/v1/ltm/pools?environment={env_number}&apiToken={api_token}"
    cookies = {"apiToken": api_token}
    
    response = requests.get(pools_url, headers=HEADERS, verify=False, cookies=cookies)
    try:
        response.raise_for_status()
    except requests.exceptions.HTTPError as e:
        log_message(f"Error Getting Pools: {str(e)}")
        return None

    res = response.json()

    return res.get('pools', [])

def get_vips(api_token, env_number=None):
    """
    Gets all available VIPs for a given environment
        INPUT:      String - API token, Int - Environment number
        RETURNS:    List - List of VIPs or None on failure
    """
    vips_url = f"{BASE_URL}/v1/ltm/virtualServers?apiToken={api_token}"
    if env_number:
        vips_url = f"{BASE_URL}/v1/ltm/virtualServers?environment={env_number}&apiToken={api_token}"
    
    cookies = {"apiToken": api_token}
    
    response = requests.get(vips_url, headers=HEADERS, verify=False, cookies=cookies)
    try:
        response.raise_for_status()
    except requests.exceptions.HTTPError as e:
        log_message(f"Error Getting VIPs: {str(e)}")
        return None
    
    res = response.json()
    return res.get('virtualServers', [])

def get_pool_members(api_token, pool_id):
    """
    Gets all members of a specific pool
        INPUT:      String - API token, Int/String - Pool ID
        RETURNS:    List - List of pool members or None on failure
    """
    members_url = f"{BASE_URL}/v1/ltm/pools/{pool_id}/members?apiToken={api_token}"
    cookies = {"apiToken": api_token}
    
    response = requests.get(members_url, headers=HEADERS, verify=False, cookies=cookies)
    try:
        response.raise_for_status()
    except requests.exceptions.HTTPError as e:
        log_message(f"Error Getting Pool Members: {str(e)}")
        return None
    
    res = response.json()
    members = res.get('members', [])
    
    log_message(f"Found {len(members)} members in pool {pool_id}")
    for member in members:
        log_message(f"  Member: {member.get('ip', 'N/A')}:{member.get('port', 'N/A')}")
    
    return members

def add_pool_member(api_token, pool_id, ip, port):
    """
    Adds a new member to a specific pool
        INPUT:      String - API token, Int/String - Pool ID, String - IP address, Int/String - Port
        RETURNS:    Bool - Success or failure
    """
    members_url = f"{BASE_URL}/v1/ltm/pools/{pool_id}/members?apiToken={api_token}"
    cookies = {"apiToken": api_token}
    
    body = {
        "ip": str(ip),
        "port": str(port),
        "adminState": "enabled",
    }
    
    response = requests.post(members_url, data=json.dumps(body), headers=HEADERS, verify=False, cookies=cookies)
    try:
        response.raise_for_status()
    except requests.exceptions.HTTPError as e:
        log_message(f"Error Adding Pool Member: {str(e)}")
        return False
    
    log_message(f"Successfully added member {ip}:{port} to pool {pool_id}")
    return True

def delete_pool(api_token, pool_id):
    """
    Deletes a pool by ID
        INPUT:      String - API token, Int - Pool ID
        RETURNS:    Bool - Success or failure
    """
    pool_url = f"{BASE_URL}v1/ltm/pools/{pool_id}?apiToken={api_token}"
    cookies = {"apiToken": api_token}
    
    response = requests.delete(pool_url, headers=HEADERS, verify=False, cookies=cookies)
    try:
        response.raise_for_status()
    except requests.exceptions.HTTPError as e:
        log_message(f"Error Deleting Pool: {str(e)}")
        return False
    
    log_message(f"Successfully deleted pool with ID: {pool_id}")
    return True

def delete_vip(api_token, vip_id):
    """
    Deletes a VIP by ID
        INPUT:      String - API token, Int - VIP ID
        RETURNS:    Bool - Success or failure
    """
    vip_url = f"{BASE_URL}v1/ltm/virtualServers/{vip_id}?apiToken={api_token}"
    cookies = {"apiToken": api_token}
    
    response = requests.delete(vip_url, headers=HEADERS, verify=False, cookies=cookies)
    try:
        response.raise_for_status()
    except requests.exceptions.HTTPError as e:
        log_message(f"Error Deleting VIP: {str(e)}")
        return False
    
    log_message(f"Successfully deleted VIP with ID: {vip_id}")
    return True

def attach_vip_to_pool(api_token, vip, pool_id):
    """
    Tries to attach a customer VIP to CaaS pool
        INPUT:      String - API token, Dict - VIP object, Int - Pool ID
        RETURNS:    Bool - Success or failure
    """
    # Prepare Call
    attach_url = f"{BASE_URL}v1/ltm/virtualServers/{vip['id']}?apiToken={api_token}"
    body = {"pool": pool_id}
    cookies = {"apiToken": api_token}

    # Send PUT request
    response = requests.put(attach_url, data=json.dumps(body), headers=HEADERS, verify=False, cookies=cookies)
    try:
        response.raise_for_status()
    except requests.exceptions.HTTPError as e:
        log_message("Error Attaching VIP to Pool")
        log_message(str(e))
        return False

    # Parse response
    res = response.json()
    if res['code'] != 200:
        log_message("Error Attaching VIP to Pool")
        return False
    return True

# Example usage and utility functions
def create_simple_logger():
    """Simple logger implementation for demonstration"""
    class SimpleLogger:
        def log(self, message):
            print(f"[LOG] {message}")
    return SimpleLogger()

def main():
    """Main function for creating and managing Highwire VIPs and Pools with Rancher integration"""
    import argparse
    
    parser = argparse.ArgumentParser(description='Create or manage Highwire VIPs and Pools with Rancher integration')
    subparsers = parser.add_subparsers(dest='action', help='Available actions')
    
    # Create subcommand
    create_parser = subparsers.add_parser('create', help='Create VIP and Pool for a Rancher cluster')
    create_parser.add_argument('--highwire-environment', required=True, 
                               help='Highwire environment ID')
    create_parser.add_argument('--loadbalancer-name', required=True, 
                               help='Load balancer name')
    create_parser.add_argument('--vip-port', type=int, required=True, 
                               help='Virtual IP port number')
    create_parser.add_argument('--pool-port', type=int, required=True, 
                               help='Pool port number')
    create_parser.add_argument('--rancher-cluster-name', required=True, 
                               help='Rancher cluster name')
    create_parser.add_argument('--vip-ip', type=str, 
                               help='Optional: Specific IP address for the VIP (if not provided, a private IP will be assigned)')
    
    # List VIPs subcommand
    list_vips_parser = subparsers.add_parser('list-vips', help='List all VIPs')
    list_vips_parser.add_argument('--environment-id', type=str,
                                  help='Optional: Environment ID to list VIPs from (if not provided, lists from all environments)')
    
    # List Pools subcommand
    list_pools_parser = subparsers.add_parser('list-pools', help='List all Pools')
    list_pools_parser.add_argument('--environment-id', type=str,
                                  help='Optional: Environment ID to list Pools from (if not provided, lists from all environments)')

    # List Pool Members subcommand
    list_members_parser = subparsers.add_parser('list-members', help='List members of a specific pool')
    list_members_parser.add_argument('--pool-id', type=str, required=True,
                                    help='Pool ID to list members from')

    # Update pool members subcommand based on existing rancher k8s cluster worker nodes
    update_members_parser = subparsers.add_parser('update-members', help='Update pool members based on existing workers')
    update_members_parser.add_argument('--pool-id', type=str, required=True, help='Pool ID where members will be updated')
    update_members_parser.add_argument('--cluster-name', type=str, required=True, help='Rancher cluster name')
    update_members_parser.add_argument('--pool-port', type=int, required=True, help='Pool port number')

    args = parser.parse_args()
    
    if args.action is None:
        parser.print_help()
        return 1
    
    # Authenticate with Highwire for all actions
    api_token = get_highwire_auth()
    if not api_token:
        log_message("Failed to authenticate with Highwire")
        return 1
    
    if args.action == 'create':
        # Validate environment variables for Rancher (only needed for create)
        # rancher_config = get_rancher_config()
        # if not rancher_config:
        #     log_message("Failed to get Rancher configuration from environment variables")
        #     return 1
        
        # log_message(f"Rancher URL: {rancher_config['url']}")
        
        # # Get appropriate nodes from Rancher cluster to use as pool members
        # log_message(f"Fetching appropriate nodes from Rancher cluster '{args.rancher_cluster_name}' for pool members")
        # nodes = get_pool_member_nodes(rancher_config, args.rancher_cluster_name)
            
        # if nodes is None:
        #     log_message("Failed to retrieve worker nodes from Rancher")
        #     return 1
            
        # if not nodes:
        #     log_message(f"No worker nodes found in cluster '{args.rancher_cluster_name}'. Cannot create pool without members.")
        #     return 1

        # # Create pool members list from worker node IPs
        # pool_members = []
        # for node in nodes:
        #     # Prefer internal IP, fall back to external IP if internal is not available
        #     node_ip = node['internal_ip'] or node['external_ip']
        #     if node_ip:
        #         pool_members.append({
        #             "ip": node_ip,
        #             "port": args.pool_port,
        #             "adminState": "enabled",
        #             # "name": node['name'],  # Include node name for easier identification
        #             # "connectionLimit": "",
        #             # "priorityGroup":"",
        #             # "ratio": "",
        #             # "monitorStatus": "",
        #         })
        #         log_message(f"Added pool member: {node['name']} ({node_ip}:{args.pool_port})")
        #     else:
        #         log_message(f"Warning: Node '{node['name']}' has no IP address, skipping")
        
        # if not pool_members:
        #     log_message("No valid worker node IPs found. Cannot create pool without members.")
        #     return 1

        # Log the operation details
        log_message(f"Creating load balancer '{args.loadbalancer_name}' for Rancher cluster '{args.rancher_cluster_name}'")
        log_message(f"Highwire environment: {args.highwire_environment}, VIP Port: {args.vip_port}, Pool Port: {args.pool_port}")
        if args.vip_ip:
            log_message(f"Using specified VIP IP: {args.vip_ip}")
        else:
            log_message("VIP IP will be automatically assigned")
        #log_message(f"Pool will have {len(pool_members)} members from worker nodes")
        
        # Create VIP and Pool with worker node IPs as pool members
        result = create_vip_and_pool(api_token, args.loadbalancer_name, args.vip_port, args.pool_port,
                                    args.highwire_environment, None, args.vip_ip)
        
        if result:
            log_message("VIP and Pool created successfully!")
            log_message(f"VIP ID: {result['vip']['id']}")
            log_message(f"Pool ID: {result['pool']['id']}")
            print(json.dumps(result, indent=2))
        else:
            log_message("Failed to create VIP and Pool")
            return 1
    
    elif args.action == 'list-vips':
        if args.environment_id:
            log_message(f"Retrieving VIPs from environment ID {args.environment_id}...")
        else:
            log_message("Retrieving VIPs from all environments...")
        
        list_all_vips(api_token, args.environment_id)
        
    elif args.action == 'list-pools':
        if args.environment_id:
            log_message(f"Retrieving Pools from environment ID {args.environment_id}...")
        else:
            log_message("Retrieving Pools from all environments...")
        
        list_all_pools(api_token, args.environment_id)   

    elif args.action == 'list-members':
        log_message(f"Retrieving members from pool ID {args.pool_id}...")
        
        members = get_pool_members(api_token, args.pool_id)
        if members is None:
            log_message(f"Failed to retrieve members from pool {args.pool_id}")
            return 1
        
        # Display members in a formatted table
        print("\nPool Members:")
        print("-" * 80)
        print(f"{'IP Address':<15} {'Port':<8} {'Status':<15} {'Connection Limit':<15}")
        print("-" * 80)
        
        for member in members:
            ip = str(member.get('ip', 'N/A'))
            port = str(member.get('port', 'N/A'))
            status = str(member.get('adminState', 'N/A'))
            conn_limit = str(member.get('connectionLimit', 'N/A'))
            
            print(f"{ip:<15} {port:<8} {status:<15} {conn_limit:<15}")
        
        print("-" * 80)
        print(f"Total Members: {len(members)}")

    elif args.action == 'update-members':
        # Validate environment variables for Rancher (only needed for create)
        rancher_config = get_rancher_config()
        if not rancher_config:
            log_message("Failed to get Rancher configuration from environment variables")
            return 1
        
        log_message(f"Rancher URL: {rancher_config['url']}")
        
        # Get appropriate nodes from Rancher cluster to use as pool members
        log_message(f"Fetching appropriate nodes from Rancher cluster '{args.cluster_name}' for pool members")
        nodes = get_pool_member_nodes(rancher_config, args.cluster_name)
            
        if nodes is None:
            log_message("Failed to retrieve worker nodes from Rancher")
            return 1
            
        if not nodes:
            log_message(f"No worker nodes found in cluster '{args.cluster_name}'. Cannot update pool without members.")
            return 1
        
        # Get current members from pool
        log_message(f"Fetching current members from pool ID {args.pool_id}")
        current_members = get_pool_members(api_token, args.pool_id)
        
        # Create new pool members list from worker node IPs
        new_pool_members = []
        for node in nodes:
            # Prefer internal IP, fall back to external IP if internal is not available
            node_ip = node['internal_ip'] or node['external_ip']
            
            # Check if ip is not none and does not exist in the current members
            if node_ip:
                member_exists = any(member.get('ip') == node_ip 
                                   for member in current_members)
                if not member_exists:
                    if add_pool_member(api_token, args.pool_id, node_ip, args.pool_port):
                        log_message(f"Added new pool member: {node['name']} ({node_ip}:{args.pool_port})")
                    else:
                        log_message(f"Failed to add new pool member: {node['name']} ({node_ip}:{args.pool_port})")
                else:
                    log_message(f"Member {node_ip}:{args.pool_port} already exists in pool, skipping")
            else:
                log_message(f"Warning: Node '{node['name']}' has no IP address, skipping")
        
    return 0


if __name__ == "__main__":
    import sys
    sys.exit(main())
