def collect_keys(value, output):
    if isinstance(value, dict):
        for key, child in value.items():
            output.add(key)
            collect_keys(child, output)
    elif isinstance(value, list):
        for child in value:
            collect_keys(child, output)


def assert_public_view(view, seat):
    keys = set()
    collect_keys(view, keys)
    forbidden = {
        "Front": {"cat", "visibleCat", "catAttack", "attackKind", "attackImpactAt", "attackTelegraphAt", "rows"},
        "Rear": {"rows", "forwardRows", "returnCenterIn", "partnerWarning", "energy", "cooldown"},
        "Cat": {"rows", "forwardRows", "decision", "laneSignal", "partnerWarning", "pings", "coins", "score", "combo", "course", "level", "segment"},
    }[seat]
    leaked = sorted(keys & forbidden)
    if leaked:
        raise AssertionError(f"{seat} public view leaks hidden keys: {leaked}")


FRONT_RULES = """You are the Front seat of a two-rider cart fleeing a cat. Team goal: reach the finish with as many lives and coins as possible. You see only the forward track, visible course offers, cart status, and warnings sent by Rear. You never see the cat or its hidden attack state. Rear alone steers the cart: your lane Ping actions are communication, not movement. Jump and Guard are your own defenses. Risk offers more reward, Steady is balanced, Recover is safer. Choose one available action; Wait is a real choice."""
REAR_RULES = """You are the Rear seat of a two-rider cart fleeing a cat. Team goal: reach the finish with as many lives and coins as possible. You see only the cat behind you, cart lane/status, visible course offers, and lane signals sent by Front. You never see forward rows, obstacles, coins, or forks. You alone steer the cart. Tackle must be met by Front's Jump and Punch by Front's Guard; warn with the matching ping. Dash and traps threaten their lane, so steer away when needed. Choose one available action; Wait is a real choice."""
CAT_RULES = """You are the Cat opponent, playing against the riders. Your goal is to damage them enough to stop the cart before the finish; passive waiting is losing. You see only your own lane, energy, cooldown and trap state plus the visible cart and riders. You never see rider pings, forward track data, or course negotiations. CatLeft/CatRight change your lane. Tackle and Punch pressure their defenses. Dash threatens the lane you occupy. CatTrap arms a hazard at your current lane. Abilities cost energy and have cooldowns; movement is free. Choose one available cat action; Wait is a real choice when resources or position are poor."""
RULES = {"Front": FRONT_RULES, "Rear": REAR_RULES, "Cat": CAT_RULES}
