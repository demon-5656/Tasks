#!/usr/bin/env python3
"""Disposable kind HA / MySQL Group Replication lab. Never operates on cloud APIs."""
import argparse
import json
import os
from pathlib import Path
import secrets
import shutil
import subprocess
import time

NAME = 'netology-clopro15-4'
PROJECT = NAME + '-db'
NODE_NET = NAME + '-nodes'
DB_NET = PROJECT + '_private'
CLIENT_IMAGE = NAME + '-mysql-client:8.4'
NODES = ['mysql-1', 'mysql-2', 'mysql-3']
NODE_IMAGE = 'kindest/node:v1.35.8@sha256:07b2536e30b803ed61d1677a79df6115f798ce64c80f9e22f6ed45afd09323c0'
MEMBERS = 'SELECT MEMBER_HOST,MEMBER_STATE,MEMBER_ROLE FROM performance_schema.replication_group_members ORDER BY MEMBER_HOST;'


class Lab:
    def __init__(self, state):
        self.state = state.resolve()
        self.root = Path(__file__).resolve().parents[1]
        if self.state == self.root or self.root in self.state.parents:
            raise RuntimeError('Keep state outside the source tree')
        self.env = {**os.environ, 'KUBECONFIG': str(self.state / 'kubeconfig'),
                    'KIND_EXPERIMENTAL_DOCKER_NETWORK': NODE_NET}
        self.compose = ['docker', 'compose', '--project-name', PROJECT, '--env-file',
                        str(self.state / 'private.env'), '-f', str(self.root / 'local-lab/compose.yaml')]

    def run(self, args, data=None, check=True, timeout=180):
        p = subprocess.run(args, input=data, text=True, capture_output=True,
                           env=self.env, timeout=timeout)
        if check and p.returncode:
            error = p.stderr
            if (self.state / 'secrets.json').exists():
                for value in self.credentials().values():
                    error = error.replace(value, '[redacted]')
            raise RuntimeError(error[-2000:])
        return p

    def credentials(self):
        return json.loads((self.state / 'secrets.json').read_text())

    def container(self, name):
        return self.run(self.compose + ['ps', '-aq', name]).stdout.strip()

    def sql(self, name, statement, check=True):
        return self.run(['docker', 'exec', '-i', self.container(name), 'mysql',
                         '--defaults-extra-file=/run/secrets/root.cnf', '--batch', '--skip-column-names'],
                        data=statement, check=check, timeout=40)

    def kubectl(self, *args, data=None):
        return self.run(['kubectl', *args], data=data, timeout=180)

    def wait(self, operation, predicate, timeout=60):
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            value = operation()
            if predicate(value):
                return value
            time.sleep(.5)
        raise RuntimeError('Readiness condition timed out')

    def topology(self):
        for name in NODES:
            p = self.sql(name, MEMBERS, check=False)
            if p.returncode == 0 and p.stdout.strip():
                return [dict(zip(['host', 'state', 'role'], line.split('\t')))
                        for line in p.stdout.splitlines()]
        raise RuntimeError('No MySQL group member is available')

    def primary(self):
        return next(r['host'] for r in self.topology() if r['state'] == 'ONLINE' and r['role'] == 'PRIMARY')

    def podsql(self, name, statement):
        info = json.loads(self.run(['docker', 'inspect', self.container(name)]).stdout)[0]
        address = info['NetworkSettings']['Networks'][DB_NET]['IPAddress']
        return self.kubectl('exec', '-n', 'netology-check', 'mysql-client', '--', 'mysql',
                            '--defaults-extra-file=/run/secrets/mysql/client.cnf', '--host=' + address,
                            '--database=netology_db', '--batch', '--skip-column-names', '--execute=' + statement).stdout

    def up(self):
        if self.state.exists() and any(self.state.iterdir()):
            raise RuntimeError('Use a new empty state directory')
        if self.run(['docker', 'ps', '-aq', '--filter', 'label=com.docker.compose.project=' + PROJECT]).stdout.strip():
            raise RuntimeError('The project already exists')
        self.state.mkdir(parents=True, mode=0o700, exist_ok=True)
        self.state.chmod(0o700)
        (self.state / 'owner.json').write_text(json.dumps({'owner': NAME}))
        sec = {'root': secrets.token_hex(24), 'recovery': secrets.token_hex(16), 'netology': secrets.token_hex(24)}
        (self.state / 'secrets.json').write_text(json.dumps(sec))
        (self.state / 'secrets.json').chmod(0o600)
        (self.state / 'root.cnf').write_text('[client]\nuser=root\npassword=' + sec['root'] + '\n')
        (self.state / 'root.cnf').chmod(0o600)
        (self.state / 'private.env').write_text(f'RUNTIME_DIR={self.state}\nMYSQL_ROOT_PASSWORD={sec["root"]}\n')
        (self.state / 'private.env').chmod(0o600)
        self.run(self.compose + ['up', '-d', '--wait', '--wait-timeout', '120'])
        # Only the fresh, owned instances may have initialization GTIDs reset.
        for name in NODES:
            databases = set(self.sql(name, 'SHOW DATABASES;').stdout.splitlines())
            if not databases <= {'mysql', 'sys', 'information_schema', 'performance_schema'}:
                raise RuntimeError('Refuse GTID reset: a user database already exists')
            self.sql(name, 'RESET BINARY LOGS AND GTIDS;')
            self.sql(name, f"SET SQL_LOG_BIN=0; CREATE USER 'recovery'@'%' IDENTIFIED BY '{sec['recovery']}' REQUIRE SSL; "
                     "GRANT REPLICATION SLAVE,CONNECTION_ADMIN,BACKUP_ADMIN,GROUP_REPLICATION_STREAM ON *.* TO 'recovery'@'%'; "
                     f"SET SQL_LOG_BIN=1; SET GLOBAL group_replication_recovery_use_ssl=ON; CHANGE REPLICATION SOURCE TO SOURCE_USER='recovery',SOURCE_PASSWORD='{sec['recovery']}' FOR CHANNEL 'group_replication_recovery';")
        self.sql('mysql-1', 'SET GLOBAL group_replication_bootstrap_group=ON; START GROUP_REPLICATION; SET GLOBAL group_replication_bootstrap_group=OFF;')
        for name in NODES[1:]:
            self.sql(name, 'START GROUP_REPLICATION;')
        self.wait(self.topology, lambda rows: sum(r['state'] == 'ONLINE' for r in rows) == 3)
        self.sql('mysql-1', f"CREATE DATABASE netology_db; CREATE USER 'netology'@'%' IDENTIFIED BY '{sec['netology']}'; "
                 "GRANT ALL PRIVILEGES ON netology_db.* TO 'netology'@'%'; CREATE TABLE netology_db.ha_probe(id INT PRIMARY KEY,message VARCHAR(100)); INSERT INTO netology_db.ha_probe VALUES(1,'before-failover');")
        self.run(['docker', 'network', 'create', '--label', 'netology.task=clopro15-4', NODE_NET])
        self.run(['kind', 'create', 'cluster', '--name', NAME, '--image', NODE_IMAGE,
                  '--config', str(self.root / 'local-lab/kind.yaml'), '--wait', '150s'], timeout=240)
        nodes = json.loads(self.kubectl('get', 'nodes', '-o', 'json').stdout)['items']
        for node in nodes:
            self.run(['docker', 'network', 'connect', DB_NET, node['metadata']['name']])
        workers = [n['metadata']['name'] for n in nodes if '-worker' in n['metadata']['name']]
        # Compose pulls by digest; it need not create the mutable mysql:8.4 tag.
        image_id = json.loads(self.run(['docker', 'inspect', self.container('mysql-1')]).stdout)[0]['Image']
        existing = self.run(['docker', 'image', 'inspect', CLIENT_IMAGE], check=False)
        if existing.returncode == 0 and json.loads(existing.stdout)[0]['Id'] != image_id:
            raise RuntimeError('The private client image tag already refers to another image')
        self.run(['docker', 'image', 'tag', image_id, CLIENT_IMAGE])
        self.run(['kind', 'load', 'docker-image', CLIENT_IMAGE, '--name', NAME, '--nodes', ','.join(workers)], timeout=150)
        (self.state / 'client.cnf').write_text('[client]\nuser=netology\npassword=' + sec['netology'] + '\n')
        (self.state / 'client.cnf').chmod(0o600)
        self.kubectl('create', 'namespace', 'netology-check')
        self.kubectl('create', 'secret', 'generic', 'mysql-client', '-n', 'netology-check',
                     '--from-file=client.cnf=' + str(self.state / 'client.cnf'))
        self.kubectl('apply', '-f', str(self.root / 'local-lab/mysql-client.yaml'))
        self.kubectl('wait', '--for=condition=Ready', 'pod/mysql-client', '-n', 'netology-check', '--timeout=90s')
        self.podsql(self.primary(), "INSERT INTO ha_probe VALUES(2,'from-kubernetes');")
        return self.check()

    def check(self, expected=3):
        network = json.loads(self.run(['docker', 'network', 'inspect', DB_NET]).stdout)[0]
        assert network['Internal'] is True
        for name in NODES:
            item = json.loads(self.run(['docker', 'inspect', self.container(name)]).stdout)[0]
            assert set(item['NetworkSettings']['Networks']) == {DB_NET}
            assert not any(item['NetworkSettings']['Ports'].values())
        members = self.topology()
        assert sum(r['state'] == 'ONLINE' for r in members) == expected, members
        primary = self.primary()
        rows = self.podsql(primary, 'SELECT id,message FROM ha_probe ORDER BY id;')
        replicated = {r['host']: self.sql(r['host'], 'SELECT id,message FROM netology_db.ha_probe ORDER BY id;').stdout
                      for r in members if r['state'] == 'ONLINE'}
        assert all(text == rows for text in replicated.values()), replicated
        nodes = json.loads(self.kubectl('get', 'nodes', '-o', 'json').stdout)['items']
        assert len(nodes) == 6 and all(any(c['type'] == 'Ready' and c['status'] == 'True'
                                         for c in n['status']['conditions']) for n in nodes)
        return {'mysql_members': members, 'primary': primary, 'pod_sql_rows': rows,
                'replica_rows': replicated, 'mysql_private_network': True, 'kubernetes_nodes': [
                    {'name': n['metadata']['name'], 'zone': n['metadata']['labels']['topology.kubernetes.io/zone'],
                     'version': n['status']['nodeInfo']['kubeletVersion']} for n in nodes], 'passed': True}

    def failover(self):
        old = self.primary()
        self.run(['docker', 'stop', '--time', '15', self.container(old)])
        self.wait(self.topology, lambda rows: any(r['state'] == 'ONLINE' and r['role'] == 'PRIMARY'
                                                and r['host'] != old for r in rows))
        new = self.primary()
        self.podsql(new, "INSERT INTO ha_probe VALUES(3,'after-failover');")
        result = self.check(expected=2)
        result['stopped_primary'] = old
        (self.state / 'stopped-primary.txt').write_text(old)
        return result

    def restore(self):
        old = (self.state / 'stopped-primary.txt').read_text()
        self.run(['docker', 'start', self.container(old)])
        self.wait(lambda: self.sql(old, 'SELECT 1;', check=False).returncode, lambda rc: rc == 0)
        self.sql(old, 'SET GLOBAL group_replication_recovery_use_ssl=ON; START GROUP_REPLICATION;')
        self.wait(self.topology, lambda rows: sum(r['state'] == 'ONLINE' for r in rows) == 3)
        return self.check()

    def down(self):
        assert json.loads((self.state / 'owner.json').read_text())['owner'] == NAME
        self.run(['kind', 'delete', 'cluster', '--name', NAME])
        self.run(self.compose + ['down', '--volumes', '--remove-orphans'])
        self.run(['docker', 'network', 'rm', NODE_NET])
        shutil.rmtree(self.state)
        return {'stopped': True, 'private_state_removed': True}

    def controlplane(self):
        node = NAME + '-control-plane'
        info = json.loads(self.run(['docker', 'inspect', node]).stdout)[0]
        assert info['Config']['Labels']['io.x-k8s.kind.cluster'] == NAME
        self.run(['docker', 'stop', '--time', '15', node])
        try:
            ready = self.wait(lambda: self.run(['kubectl', '--request-timeout=5s', 'get', '--raw=/readyz'],
                                               check=False), lambda p: p.returncode == 0)
            assert ready.stdout.strip() == 'ok'
            self.kubectl('create', 'configmap', 'ha-check', '-n', 'netology-check', '--from-literal=probe=survived')
            value = self.kubectl('get', 'configmap', 'ha-check', '-n', 'netology-check', '-o', 'jsonpath={.data.probe}').stdout
            assert value == 'survived'
            self.kubectl('delete', 'configmap', 'ha-check', '-n', 'netology-check')
        finally:
            self.run(['docker', 'start', node])
            self.kubectl('wait', '--for=condition=Ready', 'node/' + node, '--timeout=90s')
        return {'stopped_control_plane': node, 'api_ready': True,
                'api_write_read_succeeded': True, 'node_restarted': True}


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('--state-dir', type=Path, required=True)
    p.add_argument('command', choices=['up', 'check', 'failover', 'restore', 'controlplane', 'down'])
    p.add_argument('--output', type=Path)
    p.add_argument('--format', choices=['json', 'text'], default='json')
    a = p.parse_args()
    result = getattr(Lab(a.state_dir), a.command)()
    rendered = json.dumps(result, indent=2) + '\n'
    if a.output:
        a.output.parent.mkdir(parents=True, exist_ok=True)
        a.output.write_text(rendered)
    if a.format == 'json':
        print(rendered, end='')
    else:
        if 'stopped_primary' in result:
            print('Stopped primary:', result['stopped_primary'])
        for row in result.get('mysql_members', []):
            print(row['host'], row['state'], row['role'])
        if 'primary' in result:
            print('Current primary:', result['primary'])
            print('SQL from Kubernetes Pod:\n' + result['pod_sql_rows'], end='')
            print('Replica rows equal:', all(v == result['pod_sql_rows'] for v in result['replica_rows'].values()))
            print('MySQL private network:', result['mysql_private_network'])
            print('Kubernetes nodes Ready:', len(result['kubernetes_nodes']))
        else:
            print(result)


if __name__ == '__main__':
    main()
