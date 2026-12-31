// rustc --edition 2021 macro-splicing.rs -o /tmp/macro-splicing
macro_rules! plus_one {
    ($e:expr) => {{
        let t = 1;
        $e + t
    }};
}

macro_rules! twice {
    ($e:expr) => { $e * $e };
}

macro_rules! square {
    ($e:expr) => {{
        let t = $e;
        t * t
    }};
}

macro_rules! squares {
    ($($e:expr),* $(,)?) => { [$(square!($e)),*] };
}

fn main() {
    let t = 10;
    assert_eq!(plus_one!(t), 11);
    assert_eq!(twice!(1 + 2), 9);
    assert_eq!(squares!(1, 2 + 1, 4,), [1, 9, 16]);

    let mut calls = 0;
    let mut next = || { calls += 1; 4 };
    assert_eq!(1 + square!(next()), 17);
    assert_eq!(calls, 1);
    let mut next = || { calls += 1; 4 };
    assert_eq!(1 + twice!(next()), 17);
    assert_eq!(calls, 3);
    println!("all checks passed");
}
