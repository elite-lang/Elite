import ownership;
import legacy;

func bump(n: mut ref Int) -> Int {
    return legacy.increment(mut ref n);
}

func read(n: ref Int) -> Int {
    return legacy.load(ref n);
}
