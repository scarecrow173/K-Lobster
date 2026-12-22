# /// script
# requires-python = ">=3.11"
# dependencies = ["mcp>=1.12,<2"]
# ///
import asyncio
import json
import re
import unittest
from contextlib import asynccontextmanager
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

import play_studio_agent
from play_seat_host import lune_seat
from play_studio_agent import RoundDriver, StudioExchange


class JournalTest(unittest.TestCase):
    def test_lune_seats_do_not_start_another_round(self):
        async def exercise():
            path = Path("games/tandem-rails/playtest/seatHost.luau")
            trial = dict(controllers={"Front": "agent", "Cat": "fixed-policy"},
                         players={"Front": {}, "Cat": {"reaction": 0.3}}, offset=0, opponent="HybridCat")
            async with lune_seat(path, trial, "Front") as front, lune_seat(path, trial, "Cat") as cat:
                self.assertEqual([[0.2, "Jump"]], await front(choice="Jump", plans={"Jump": [[0.2, "Jump"]]}))
                view = dict(elapsed=1, lane=1, catLane=0, catActions=["CatRight"])
                self.assertEqual([[0, "CatRight"]], await cat(view=view))
                self.assertFalse(await cat(view=view))
        asyncio.run(exercise())

    def test_only_running_clock_is_extrapolated(self):
        async def observe(status):
            async def execute(client, code):
                return json.dumps({"states": {"game": dict(status=status, elapsed=30.5,
                                                          snapshotAge=0.5, remaining=2)}})
            driver = SimpleNamespace(clients={"Front": "client"}, execute=execute,
                                     state_key="game", countdowns=("remaining",))
            driver.read_observation = lambda role: RoundDriver.read_observation(driver, role)
            return await RoundDriver.observe_one(driver, "Front")

        for status in ("Failed", "Clear", "Choosing", "Running"):
            state, elapsed, _ = asyncio.run(observe(status))
            self.assertEqual(state["elapsed"], elapsed)
            if status == "Running":
                self.assertGreaterEqual(elapsed, 31)
                self.assertLessEqual(state["remaining"], 1.5)
            else:
                self.assertEqual((30.5, 2), (elapsed, state["remaining"]))

    def test_server_order_includes_non_agent_seats(self):
        entries = [{"sequence": 1, "elapsed": 1, "role": "Front", "action": "Jump"},
                   {"sequence": 2, "elapsed": 1, "role": "Rear", "action": "Left"}]
        roles = ["Front", "Rear"]
        rows = play_studio_agent.journal_rows(entries, roles)
        self.assertEqual([row["seat"] for row in rows], roles)
        with self.assertRaises(ValueError):
            play_studio_agent.journal_rows(entries[1:], roles)


class TwoSeatDriver(RoundDriver):
    roles = ('Front', 'Rear')
    rules = {'Front': 'front rules', 'Rear': 'rear rules'}
    state_key = 'game'
    timeout = 2

    async def start_round(self, observed):
        _, elapsed, received = observed['Front']
        self.sync_clock(elapsed, received)

    def step(self, observed):
        inputs = [event for event in self.events if event['kind'] == 'input']
        if len(inputs) >= 2:
            return {'clear': True}

    def input_chain(self, request, action, context):
        raise AssertionError('recorded seats must not expand inference actions')


def adapter_for(driver):
    return SimpleNamespace(Driver=driver, __file__=__file__)


def dispatch_action(code):
    match = re.search(r"b:Invoke\('dispatch',(\"(?:\\.|[^\"])*\"),true\)", code)
    return json.loads(match.group(1)) if match else None


class StudioSeatsTest(unittest.TestCase):
    def test_server_agent_requires_no_client_and_cannot_capture(self):
        tandem = play_studio_agent.load_adapter(Path('games/tandem-rails/playtest'))
        kwargs = dict(controllers={"Front": "human", "Cat": "cpu"}, spectator=False,
                      server_roles=["Rear"], server="server")
        exchange = StudioExchange(["human"], tandem, {}, **kwargs)
        self.assertEqual(("Front",), exchange.client_roles)
        self.assertEqual({"Rear"}, set(exchange.seat_rules))
        with self.assertRaises(ValueError):
            StudioExchange(["human"], tandem, {}, **kwargs, perceptions={"Rear": "screen"}, multimodal=True)
        with self.assertRaises(ValueError):
            StudioExchange(["server"], tandem, {}, **kwargs)
        with self.assertRaises(ValueError):
            StudioExchange(["human"], tandem, {}, **dict(kwargs, server_roles=["Front"]))

    def test_controllers_compose_clients_and_agent_rules(self):
        tandem = play_studio_agent.load_adapter(Path('games/tandem-rails/playtest'))
        config = {'variants': {'Hybrid': 'StartHybrid'}}
        exchange = StudioExchange(
            ['front', 'rear', 'watch'], tandem, config,
            controllers={'Front': 'human', 'Cat': 'cpu'}, spectator=True)

        self.assertEqual(('Front', 'Rear', 'Spectator'), exchange.client_roles)
        self.assertEqual(['front', 'rear', 'watch'], exchange.clients)
        self.assertEqual({'Rear': tandem.Driver.rules['Rear']}, exchange.seat_rules)
        self.assertEqual({'Front': 'human', 'Rear': 'agent', 'Cat': 'cpu'}, exchange.controllers)

        without_spectator = StudioExchange(
            ['front', 'rear', 'cat'], tandem, config, spectator=False)
        self.assertEqual(('Front', 'Rear', 'Cat'), without_spectator.client_roles)
        self.assertEqual(set(tandem.Driver.rules), set(without_spectator.seat_rules))
        mixed = StudioExchange(['rear', 'cat'], tandem, config, spectator=False,
                               controllers={'Front': 'cpu', 'Rear': 'fixed-policy', 'Cat': 'agent'})
        self.assertEqual(('Rear', 'Cat'), mixed.client_roles)
        self.assertEqual({'Cat': tandem.Driver.rules['Cat']}, mixed.seat_rules)

    def test_explicit_spectator_can_follow_generic_noncpu_roles(self):
        adapter = adapter_for(TwoSeatDriver)
        exchange = StudioExchange(['front', 'rear', 'watch'], adapter, {}, spectator=True,
                                  controllers={'Rear': 'human'})
        self.assertEqual(('Front', 'Rear', 'Spectator'), exchange.client_roles)
        self.assertEqual({'Front': 'front rules'}, exchange.seat_rules)
        with self.assertRaisesRegex(ValueError, 'Front.*Rear'):
            StudioExchange(['front'], adapter, {}, spectator=False)

    def test_recording_validation_rejects_out_of_order_inputs_before_connecting(self):
        adapter = adapter_for(TwoSeatDriver)
        exchange = StudioExchange(['front', 'rear'], adapter, {}, spectator=False,
                                  controllers={'Front': 'recorded', 'Rear': 'human'})
        trial = {'recording': [
            {'at': 0.2, 'seat': 'Front', 'action': 'Right'},
            {'at': 0.1, 'seat': 'Front', 'action': 'Left'},
        ]}
        entered = False

        @asynccontextmanager
        async def connect():
            nonlocal entered
            entered = True
            yield None

        with patch.object(play_studio_agent, 'connect', connect):
            with self.assertRaisesRegex(ValueError, 'out-of-order'):
                exchange(None, trial, lambda request: 'Wait')
        self.assertFalse(entered)
        with self.assertRaisesRegex(ValueError, 'invalid or out-of-order'):
            exchange.recording_rows({'recording': [{'at': 0, 'seat': 'Rear', 'action': 'Jump'}]})
        with self.assertRaisesRegex(ValueError, 'do not match'):
            exchange.recording_rows({'controllers': {'Front': 'recorded', 'Rear': 'agent'}})

    def test_recorded_primitives_replay_in_order_without_inference(self):
        adapter = adapter_for(TwoSeatDriver)
        exchange = StudioExchange(['front', 'rear'], adapter, {}, spectator=False, poll_interval=0.01,
                                  controllers={'Front': 'recorded', 'Rear': 'human'})
        self.assertEqual({}, exchange.seat_rules)
        dispatched = []

        async def call(tool, *, studio_id, datamodel_type, code):
            self.assertEqual(('execute_luau', 'Client'), (tool, datamodel_type))
            if code == play_studio_agent.OBSERVE_CODE:
                return json.dumps({'states': {'game': {'elapsed': 0, 'status': 'Running'}}})
            action = dispatch_action(code)
            self.assertIsNotNone(action)
            dispatched.append((studio_id, action))
            return True

        @asynccontextmanager
        async def connect():
            yield call

        trial = {'recording': [
            {'at': 0, 'seat': 'Front', 'action': 'Left'},
            {'at': 0, 'seat': 'Front', 'action': 'Right'},
        ]}

        def unexpected_inference(request):
            raise AssertionError(f'unexpected inference request: {request}')

        with patch.object(play_studio_agent, 'connect', connect):
            result = exchange(None, trial, unexpected_inference)
        self.assertTrue(result['clear'])
        self.assertEqual([('front', 'Left'), ('front', 'Right')], dispatched)
        inputs = [event['value'] for event in result['events'] if event['kind'] == 'input']
        self.assertEqual(['Left', 'Right'], inputs)
        self.assertFalse(any(event['kind'] == 'decisionInput' for event in result['events']))

    def test_cpu_cat_and_human_front_arrangement_use_only_agent_client_inputs(self):
        tandem = play_studio_agent.load_adapter(Path('games/tandem-rails/playtest'))
        config = {'variants': {'Hybrid': 'StartHybrid'}}
        exchange = StudioExchange(
            ['front', 'rear', 'watch'], tandem, config,
            controllers={'Front': 'human', 'Cat': 'cpu'}, spectator=True)
        trial = {'opponent': 'HybridCat', 'players': {}, 'offset': 0, 'variant': 'Hybrid'}
        driver = tandem.Driver(exchange, trial, lambda request: 'Wait')
        dispatched = []
        actual = {'front': 'Front', 'rear': 'Spectator', 'watch': 'Spectator'}

        async def execute(client, code):
            if code == play_studio_agent.OBSERVE_CODE:
                state = {
                    'elapsed': 0,
                    'status': 'Choosing',
                    'role': actual[client],
                    'rotation': 0,
                    'opponent': 'CPU',
                }
                return json.dumps({'states': {'tandem': state}})
            action = dispatch_action(code)
            self.assertIsNotNone(action)
            dispatched.append((client, action))
            if action == 'Watch':
                actual[client] = 'Spectator'
            elif action == 'JoinRider':
                actual[client] = 'Front' if 'Front' not in actual.values() else 'Rear'
            return True

        driver.execute = execute
        asyncio.run(driver.arrange_seats())

        self.assertEqual([('rear', 'Watch'), ('rear', 'JoinRider')], dispatched)
        self.assertNotIn('JoinCat', [action for _, action in dispatched])
        self.assertFalse(any(client in ('front', 'watch') for client, _ in dispatched))

    def test_recorded_tandem_round_replays_without_cat_or_spectator_inputs(self):
        tandem = play_studio_agent.load_adapter(Path('games/tandem-rails/playtest'))
        config = {'variants': {'Hybrid': 'StartHybrid'}}
        controllers = {'Front': 'recorded', 'Rear': 'recorded', 'Cat': 'cpu'}
        exchange = StudioExchange(['front', 'rear', 'watch'], tandem, config, poll_interval=0.01,
                                  controllers=controllers, spectator=True)
        trial = {
            'controllers': controllers,
            'opponent': 'CPU',
            'players': {},
            'offset': 0,
            'variant': 'Hybrid',
            'recording': [{'at': 0, 'seat': 'Front', 'action': 'Right'}],
        }
        actual = {'front': 'Spectator', 'rear': 'Spectator', 'watch': 'Spectator'}
        server = {'status': 'Choosing', 'mode': None}
        dispatched = []

        async def call(tool, *, studio_id, datamodel_type, code):
            self.assertEqual(('execute_luau', 'Client'), (tool, datamodel_type))
            if code == play_studio_agent.OBSERVE_CODE:
                return json.dumps({'states': {'tandem': {
                    'elapsed': 0,
                    'status': server['status'],
                    'mode': server['mode'],
                    'role': actual[studio_id],
                    'rotation': 0,
                    'opponent': 'CPU',
                    'lives': 3,
                    'segment': 0,
                }}})
            action = dispatch_action(code)
            self.assertIsNotNone(action)
            dispatched.append((studio_id, action))
            if action == 'Watch':
                actual[studio_id] = 'Spectator'
            elif action == 'JoinRider' and actual[studio_id] not in ('Front', 'Rear'):
                actual[studio_id] = 'Front' if 'Front' not in actual.values() else 'Rear'
            elif action == 'Swap' and actual[studio_id] == 'Front' and 'Rear' not in actual.values():
                actual[studio_id] = 'Rear'
            elif action == 'StartHybrid':
                server['status'] = 'Running'
                server['mode'] = 'Hybrid'
            elif action == 'Right' and server['status'] == 'Running':
                server['status'] = 'Clear'
            return True

        @asynccontextmanager
        async def connect():
            yield call

        def unexpected_inference(request):
            raise AssertionError(f'unexpected inference request: {request}')

        with patch.object(play_studio_agent, 'connect', connect):
            result = exchange(None, trial, unexpected_inference)

        self.assertTrue(result['clear'])
        self.assertEqual([
            ('front', 'Watch'), ('rear', 'Watch'),
            ('front', 'JoinRider'), ('rear', 'JoinRider'),
            ('front', 'StartHybrid'), ('front', 'Right'),
        ], dispatched)
        self.assertFalse(any(client == 'watch' or action == 'JoinCat' for client, action in dispatched))
        inputs = [event['value'] for event in result['events'] if event['kind'] == 'input']
        self.assertEqual(['Right'], inputs)

    def test_rear_agent_reserves_front_for_a_human_who_joins_manually(self):
        tandem = play_studio_agent.load_adapter(Path('games/tandem-rails/playtest'))
        config = {'variants': {'Hybrid': 'StartHybrid'}}
        exchange = StudioExchange(
            ['front', 'rear'], tandem, config,
            controllers={'Front': 'human', 'Cat': 'cpu'}, spectator=False)
        trial = {'opponent': 'CPU', 'players': {}, 'offset': 0, 'variant': 'Hybrid'}
        driver = tandem.Driver(exchange, trial, lambda request: 'Wait')
        dispatched = []
        actual = {'front': 'Spectator', 'rear': 'Spectator'}

        async def execute(client, code):
            if code == play_studio_agent.OBSERVE_CODE:
                state = {
                    'elapsed': 0,
                    'status': 'Choosing',
                    'role': actual[client],
                    'rotation': 0,
                    'opponent': 'CPU',
                }
                return json.dumps({'states': {'tandem': state}})
            action = dispatch_action(code)
            dispatched.append((client, action))
            if action == 'Watch':
                actual[client] = 'Spectator'
            elif action == 'JoinRider':
                actual[client] = 'Front' if 'Front' not in actual.values() else 'Rear'
            elif action == 'Swap' and actual[client] == 'Front':
                actual[client] = 'Rear'
                actual['front'] = 'Front'  # the human uses the opening manually
            return True

        driver.execute = execute
        asyncio.run(driver.arrange_seats())

        self.assertEqual([('rear', 'Watch'), ('rear', 'JoinRider'), ('rear', 'Swap')], dispatched)
        self.assertEqual({'front': 'Front', 'rear': 'Rear'}, actual)

    def test_human_front_is_allowed_to_start_without_injected_start_input(self):
        tandem = play_studio_agent.load_adapter(Path('games/tandem-rails/playtest'))
        config = {'variants': {'Hybrid': 'StartHybrid'}}
        exchange = StudioExchange(
            ['front', 'rear'], tandem, config,
            controllers={'Front': 'human', 'Cat': 'cpu'}, spectator=False)
        trial = {'opponent': 'CPU', 'players': {}, 'offset': 0, 'variant': 'Hybrid'}
        driver = tandem.Driver(exchange, trial, lambda request: None)
        dispatched = []

        def row(status):
            return ({'elapsed': 0, 'status': status, 'role': 'Front', 'rotation': 0, 'opponent': 'CPU'}, 0, 0)

        initial = {'Front': row('Choosing'), 'Rear': row('Choosing')}

        async def reset(observed):
            return observed

        async def arrange():
            return initial

        async def execute(client, code):
            if code == play_studio_agent.OBSERVE_CODE:
                return json.dumps({'states': {'tandem': {
                    'elapsed': 0,
                    'status': 'Running',
                    'role': 'Front' if client == 'front' else 'Rear',
                    'rotation': 0,
                    'opponent': 'CPU',
                }}})
            dispatched.append((client, dispatch_action(code)))
            return True

        driver.reset_lobby = reset
        driver.arrange_seats = arrange
        driver.execute = execute
        asyncio.run(driver.start_round(initial))

        self.assertEqual([], dispatched)


if __name__ == '__main__':
    unittest.main()
